import Foundation

/// An immutable, compiler-checked decision tree. It intentionally covers only
/// schemas whose validity is independent of annotations, reference resolution,
/// custom formats, and operational errors. Anything else uses the established
/// evaluator. No unsafe buffers, unchecked Sendable, or shared state.
enum DecisionPlan: Sendable {
  case boolean(Bool)
  case constraints([Constraint])

  indirect enum Constraint: Sendable {
    case types(Set<JSONType>)
    case constant(JSONValue)
    case enumeration([JSONValue], index: Set<JSONValue>?)
    case minimum(NumberBound, exclusive: Bool)
    case maximum(NumberBound, exclusive: Bool)
    case length(Int, minimum: Bool)
    case itemCount(Int, minimum: Bool)
    case propertyCount(Int, minimum: Bool)
    case required([JSONKey])
    case object([JSONKey: DecisionPlan], additional: DecisionPlan?)
    case items(DecisionPlan)
    case all([DecisionPlan])
    case any([DecisionPlan])
    case one([DecisionPlan])
    case not(DecisionPlan)
    case reference(Int)

    func accepts(_ instance: JSONValue, definitions: [DecisionPlan]) -> Bool {
      switch self {
      case .types(let types):
        return types.contains { type in
          type.matches(instanceType: instance.primitive)
            || (type == .integer && instance.isMathematicalInteger)
        }
      case .constant(let expected):
        return instance == expected
      case .enumeration(let values, let index):
        return index?.contains(instance) ?? values.contains(instance)
      case .minimum(let bound, let exclusive):
        guard let number = instance.numberLiteral else { return true }
        let order = bound.order(of: number)
        return exclusive ? order == .orderedDescending : order != .orderedAscending
      case .maximum(let bound, let exclusive):
        guard let number = instance.numberLiteral else { return true }
        let order = bound.order(of: number)
        return exclusive ? order == .orderedAscending : order != .orderedDescending
      case .length(let bound, let minimum):
        guard let string = instance.string else { return true }
        return minimum ? string.unicodeScalars.count >= bound : string.unicodeScalars.count <= bound
      case .itemCount(let bound, let minimum):
        guard let items = instance.array else { return true }
        return minimum ? items.count >= bound : items.count <= bound
      case .propertyCount(let bound, let minimum):
        guard let object = instance.object else { return true }
        return minimum ? object.count >= bound : object.count <= bound
      case .required(let keys):
        guard let object = instance.object else { return true }
        return keys.allSatisfy { object[$0] != nil }
      case .object(let properties, let additional):
        guard let object = instance.object else { return true }
        return object.allSatisfy { key, value in
          (properties[key] ?? additional)?.accepts(value, definitions: definitions) ?? true
        }
      case .items(let item):
        return instance.array?.allSatisfy { item.accepts($0, definitions: definitions) } ?? true
      case .all(let plans):
        return plans.allSatisfy { $0.accepts(instance, definitions: definitions) }
      case .any(let plans):
        return plans.contains { $0.accepts(instance, definitions: definitions) }
      case .one(let plans):
        var matched = false
        for plan in plans where plan.accepts(instance, definitions: definitions) {
          if matched { return false }
          matched = true
        }
        return matched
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
    allowsDefinitions: Bool = false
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
    var constraints: [Constraint] = []
    var properties: [JSONKey: DecisionPlan] = [:]
    var additional: DecisionPlan?
    var hasObjectApplicator = false

    for (key, value) in object {
      switch key.rawValue {
      case "type":
        let types: [JSONValue] = value.array ?? [value]
        let parsed = types.compactMap { $0.string.flatMap(JSONType.init(rawValue:)) }
        guard !types.isEmpty, parsed.count == types.count else { return nil }
        constraints.append(.types(Set(parsed)))
      case "const":
        constraints.append(.constant(value))
      case "enum":
        guard let values = value.array, !values.isEmpty else { return nil }
        constraints.append(.enumeration(values, index: values.count >= 32 ? Set(values) : nil))
      case "minimum", "exclusiveMinimum", "maximum", "exclusiveMaximum":
        guard let literal = value.numberLiteral else { return nil }
        let bound = NumberBound(literal)
        switch key.rawValue {
        case "minimum": constraints.append(.minimum(bound, exclusive: false))
        case "exclusiveMinimum": constraints.append(.minimum(bound, exclusive: true))
        case "maximum": constraints.append(.maximum(bound, exclusive: false))
        default: constraints.append(.maximum(bound, exclusive: true))
        }
      case "minLength", "maxLength", "minItems", "maxItems", "minProperties", "maxProperties":
        guard let number = value.numberLiteral, let bound = try? number.integerValue(),
          bound >= 0
        else { return nil }
        switch key.rawValue {
        case "minLength": constraints.append(.length(bound, minimum: true))
        case "maxLength": constraints.append(.length(bound, minimum: false))
        case "minItems": constraints.append(.itemCount(bound, minimum: true))
        case "maxItems": constraints.append(.itemCount(bound, minimum: false))
        case "minProperties": constraints.append(.propertyCount(bound, minimum: true))
        default: constraints.append(.propertyCount(bound, minimum: false))
        }
      case "required":
        guard let required = value.array else { return nil }
        let keys = required.compactMap { $0.string.map(JSONKey.init(_:)) }
        guard keys.count == required.count else { return nil }
        constraints.append(.required(keys))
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
        guard let child = keyword(Keywords.Items.self)?.decisionPlan(prepareChild) else {
          return nil
        }
        constraints.append(.items(child))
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
        case "allOf": constraints.append(.all(plans))
        case "anyOf": constraints.append(.any(plans))
        default: constraints.append(.one(plans))
        }
      case "not":
        guard let child = keyword(Keywords.Not.self)?.decisionPlan(prepareChild) else { return nil }
        constraints.append(.not(child))
      case "$defs":
        guard allowsDefinitions, value.object != nil else { return nil }
      case "$ref":
        guard let reference = value.string, let index = resolveReference?(reference) else {
          return nil
        }
        constraints.append(.reference(index))
      default:
        // In particular: $schema, $id, dynamic anchors, format,
        // patterns, multipleOf, unevaluated*, and third-party vocabularies.
        return nil
      }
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
      case .all(let plans), .any(let plans), .one(let plans):
        for plan in plans { plan.collectReferences(into: &indices) }
      default: break
      }
    }
  }

}
