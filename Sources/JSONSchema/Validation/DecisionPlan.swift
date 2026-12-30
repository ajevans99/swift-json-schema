import Foundation

/// An immutable, compiler-checked decision tree. It intentionally covers only
/// schemas whose validity is independent of annotations, reference resolution,
/// custom formats, and operational errors. Anything else uses the established
/// evaluator. No unsafe buffers, unchecked Sendable, or shared state.
enum DecisionPlan: Sendable {
  case boolean(Bool)
  case constraints([Constraint])

  indirect enum Constraint: Sendable {
    case assertion(PreparedAssertion)
    case object([JSONKey: DecisionPlan], additional: DecisionPlan?)
    case items(DecisionPlan)
    case positionalItems([DecisionPlan], additional: DecisionPlan?)
    case conditional(DecisionPlan, then: DecisionPlan?, otherwise: DecisionPlan?)
    case propertyDependencies([JSONKey: [JSONKey]], schemas: [JSONKey: DecisionPlan])
    case branches(BranchOperator, [DecisionPlan])
    case not(DecisionPlan)
    case reference(Int)

    func accepts(_ instance: JSONValue, definitions: [DecisionPlan]) -> Bool {
      switch self {
      case .assertion(let assertion):
        return assertion.accepts(instance)
      case .object(let properties, let additional):
        guard let object = instance.object else { return true }
        return object.allSatisfy { key, value in
          (properties[key] ?? additional)?.accepts(value, definitions: definitions) ?? true
        }
      case .items(let item):
        return instance.array?.allSatisfy { item.accepts($0, definitions: definitions) } ?? true
      case .positionalItems(let positional, let additional):
        guard let array = instance.array else { return true }
        for (index, value) in array.enumerated() {
          let plan = index < positional.count ? positional[index] : additional
          if plan?.accepts(value, definitions: definitions) == false { return false }
        }
        return true
      case .conditional(let condition, let then, let otherwise):
        let selected = condition.accepts(instance, definitions: definitions) ? then : otherwise
        return selected?.accepts(instance, definitions: definitions) ?? true
      case .propertyDependencies(let required, let schemas):
        guard let object = instance.object else { return true }
        for (key, names) in required where object[key] != nil {
          if !names.allSatisfy({ object[$0] != nil }) { return false }
        }
        for (key, plan) in schemas where object[key] != nil {
          if !plan.accepts(instance, definitions: definitions) { return false }
        }
        return true
      case .branches(let operation, let plans):
        return operation.evaluate(plans, mode: .pureDecision) {
          $0.accepts(instance, definitions: definitions)
        }
      case .not(let plan):
        return !plan.accepts(instance, definitions: definitions)
      case .reference(let index):
        guard definitions.indices.contains(index) else { return false }
        return definitions[index].accepts(instance, definitions: definitions)
      }
    }
  }

  func accepts(_ instance: JSONValue, definitions: [DecisionPlan] = []) -> Bool {
    switch self {
    case .boolean(let value): value
    case .constraints(let constraints):
      constraints.allSatisfy { $0.accepts(instance, definitions: definitions) }
    }
  }

  /// Declines unsupported or malformed keyword shapes instead of silently
  /// changing the semantics of the complete evaluator.
  init?(
    _ raw: JSONValue,
    steps: [KeywordStep],
    prepareChild: (Schema) -> DecisionPlan? = { $0.preparedDecisionPlan },
    resolveReference: ((String) -> Int?)? = nil,
    allowsDefinitions: Bool = false,
    dialect: Dialect = .draft2020_12,
    allowsRootIdentity: Bool = false,
    allowsInertFormat: Bool = false
  ) {
    if case .boolean(let value) = raw {
      self = .boolean(value)
      return
    }
    guard let object = raw.object else { return nil }
    // Applicator children were compiled by ObjectSchema already. Reuse their
    // immutable, copy-on-write plan storage instead of parsing a second tree.
    func keyword<T: Keyword>(_ type: T.Type) -> T? {
      steps.lazy.map { $0.invocation.keyword }.first { $0 is T } as? T
    }
    // Draft 7's actual compiled plan suppresses every sibling except the
    // dialect declaration.  Do not interpret ignored assertions/unknown
    // keywords, even when they are malformed.
    if dialect.referenceOverridesSiblings, let reference = object["$ref"] {
      guard keyword(Keywords.Reference.self) != nil,
        let string = reference.string, let index = resolveReference?(string)
      else { return nil }
      self = .constraints([.reference(index)])
      return
    }
    var constraints: [Constraint] = []
    var properties: [JSONKey: DecisionPlan] = [:]
    var additional: DecisionPlan?
    var hasObjectApplicator = false
    var condition: DecisionPlan?
    var thenPlan: DecisionPlan?
    var otherwisePlan: DecisionPlan?
    var positional: [DecisionPlan]?
    var additionalItems: DecisionPlan?

    for (key, value) in object {
      switch key.rawValue {
      case "type", "const", "enum", "minimum", "exclusiveMinimum", "maximum", "exclusiveMaximum",
        "minLength", "maxLength", "minItems", "maxItems", "minProperties", "maxProperties",
        "required", "uniqueItems":
        guard
          let keyword = steps.first(where: { $0.name == key.rawValue })?.invocation.keyword
            as? any PreparedAssertionKeyword,
          let assertion = keyword.decisionAssertion
        else { return nil }
        constraints.append(.assertion(assertion))
      case "properties":
        guard let values = value.object else { return nil }
        hasObjectApplicator = true
        guard let plans = keyword(Keywords.Properties.self)?.decisionPlans(prepareChild),
          plans.count == values.count
        else { return nil }
        properties = plans
      case "additionalProperties":
        guard let plan = keyword(Keywords.AdditionalProperties.self)?.decisionPlan(prepareChild)
        else { return nil }
        hasObjectApplicator = true
        additional = plan
      case "items":
        if dialect == .draft7 {
          guard let items = keyword(Keywords.Draft7.Items.self) else { return nil }
          if value.array != nil {
            guard let plans = items.positionalDecisionPlans(prepareChild), !plans.isEmpty
            else { return nil }
            positional = plans
          } else {
            guard let child = items.everyDecisionPlan(prepareChild) else { return nil }
            constraints.append(.items(child))
          }
        } else {
          guard let child = keyword(Keywords.Items.self)?.decisionPlan(prepareChild) else {
            return nil
          }
          constraints.append(.items(child))
        }
      case "additionalItems":
        guard dialect == .draft7,
          let child = keyword(Keywords.Draft7.AdditionalItems.self)?.decisionPlan(prepareChild)
        else { return nil }
        additionalItems = child
      case "dependencies":
        guard dialect == .draft7,
          let dependencies = keyword(Keywords.Draft7.Dependencies.self)?.decisionPlans(prepareChild)
        else { return nil }
        constraints.append(
          .propertyDependencies(dependencies.required, schemas: dependencies.schemas)
        )
      case "if":
        guard let plan = keyword(Keywords.If.self)?.decisionPlan(prepareChild) else { return nil }
        condition = plan
      case "then":
        guard let plan = keyword(Keywords.Then.self)?.decisionPlan(prepareChild) else { return nil }
        thenPlan = plan
      case "else":
        guard let plan = keyword(Keywords.Else.self)?.decisionPlan(prepareChild) else { return nil }
        otherwisePlan = plan
      case "allOf", "anyOf", "oneOf":
        guard let values = value.array, !values.isEmpty else { return nil }
        let prepared: [DecisionPlan]? =
          switch key.rawValue {
          case "allOf": keyword(Keywords.AllOf.self)?.decisionPlans(prepareChild)
          case "anyOf": keyword(Keywords.AnyOf.self)?.decisionPlans(prepareChild)
          default: keyword(Keywords.OneOf.self)?.decisionPlans(prepareChild)
          }
        guard let plans = prepared, plans.count == values.count else { return nil }
        switch key.rawValue {
        case "allOf": constraints.append(.branches(.all, plans))
        case "anyOf": constraints.append(.branches(.any, plans))
        default: constraints.append(.branches(.one, plans))
        }
      case "not":
        guard let child = keyword(Keywords.Not.self)?.decisionPlan(prepareChild) else { return nil }
        constraints.append(.not(child))
      case "$defs", "definitions":
        guard allowsDefinitions, value.object != nil,
          (key.rawValue == "$defs" && dialect == .draft2020_12
            && keyword(Keywords.Defs.self) != nil)
            || (key.rawValue == "definitions" && dialect == .draft7
              && keyword(Keywords.Draft7.Definitions.self) != nil)
            || (key.rawValue == "$defs" && dialect == .draft7
              && keyword(Keywords.Draft7.Defs.self) != nil)
        else { return nil }
      case "$schema":
        guard allowsRootIdentity, let uri = value.string, Dialect(uri: uri) == dialect,
          keyword(Keywords.SchemaKeyword.self) != nil
        else { return nil }
      case "$id":
        // Identity was checked against the actual compiled resource before
        // constructing this plan. Never ignore rebasing at an arbitrary child.
        guard allowsRootIdentity,
          keyword(Keywords.Identifier.self) != nil
            || keyword(Keywords.Draft7.Identifier.self) != nil
        else { return nil }
      case "$comment":
        guard value.string != nil, keyword(Keywords.Comment.self) != nil else { return nil }
      case "title", "description", "default", "examples", "deprecated", "readOnly", "writeOnly",
        "contentEncoding", "contentMediaType", "contentSchema":
        // Only registered, classified annotation-producing instructions are
        // inert for a pure decision. The detailed evaluator still records them.
        guard let step = steps.first(where: { $0.name == key.rawValue }),
          step.invocation.keyword is any MetadataKeyword
            || step.invocation.keyword is any ContentKeyword
        else { return nil }
        switch key.rawValue {
        case "title", "description", "contentEncoding", "contentMediaType":
          guard value.string != nil else { return nil }
        case "examples":
          guard value.array != nil else { return nil }
        case "deprecated", "readOnly", "writeOnly":
          guard value.boolean != nil else { return nil }
        case "contentSchema":
          guard value.object != nil || value.boolean != nil else { return nil }
        default: break  // 'default' may contain any JSON value.
        }
      case "format":
        guard allowsInertFormat, value.string != nil, keyword(Keywords.Format.self) != nil
        else { return nil }
      case "$ref":
        guard let reference = value.string, let index = resolveReference?(reference) else {
          return nil
        }
        constraints.append(.reference(index))
      default:
        // In particular: dynamic anchors, patterns, multipleOf,
        // unevaluated*, and third-party vocabularies.
        return nil
      }
    }
    if let positional {
      constraints.append(.positionalItems(positional, additional: additionalItems))
    }
    if let condition {
      constraints.append(.conditional(condition, then: thenPlan, otherwise: otherwisePlan))
    }
    if hasObjectApplicator {
      constraints.append(.object(properties, additional: additional))
    }
    self = .constraints(constraints)
  }

  /// Reference edges are collected once while preparing the immutable graph.
  func collectReferences(into indices: inout Set<Int>) {
    guard case .constraints(let constraints) = self else { return }
    for constraint in constraints {
      switch constraint {
      case .reference(let index):
        indices.insert(index)
      case .object(let properties, let additional):
        for plan in properties.values { plan.collectReferences(into: &indices) }
        additional?.collectReferences(into: &indices)
      case .items(let plan), .not(let plan):
        plan.collectReferences(into: &indices)
      case .branches(_, let plans):
        for plan in plans { plan.collectReferences(into: &indices) }
      case .positionalItems(let plans, let additional):
        for plan in plans { plan.collectReferences(into: &indices) }
        additional?.collectReferences(into: &indices)
      case .conditional(let condition, let then, let otherwise):
        condition.collectReferences(into: &indices)
        then?.collectReferences(into: &indices)
        otherwise?.collectReferences(into: &indices)
      case .propertyDependencies(_, let schemas):
        for plan in schemas.values { plan.collectReferences(into: &indices) }
      default: break
      }
    }
  }

}
