import JSONSchema

enum ParsingScope {
  /// Where parsing is, as a class because it changes all the time.
  final class State: Sendable {
    let evaluation: SchemaEvaluation?
    private let document: Document
    private let parent: State?
    private let isTargetOfReference: Bool

    var context: Context { document.context }
    var rootSchema: JSONValue { document.rootSchema }

    init(evaluation: SchemaEvaluation, context: Context, rootSchema: JSONValue? = nil) {
      self.evaluation = evaluation
      self.document = Document(
        evaluation: rootSchema == nil ? evaluation : nil,
        context: context,
        rootSchema: rootSchema ?? evaluation.schema
      )
      self.parent = nil
      self.isTargetOfReference = false
    }

    private init(evaluation: SchemaEvaluation?, parent: State, throughReference: Bool) {
      self.evaluation = evaluation
      self.document = parent.document
      self.parent = parent
      self.isTargetOfReference = throughReference
    }

    func descending(
      to evaluation: SchemaEvaluation?,
      throughReference: Bool = false
    ) -> State {
      State(evaluation: evaluation, parent: self, throughReference: throughReference)
    }

    /// Whether a schema that doesn't refer to anything around it means the same on its own.
    var allowsIndependentEvaluation: Bool {
      // Looking through the root schema and the targets of references covers everything in between.
      guard let parent else { return !Self.hasCustomVocabulary(evaluation) }
      guard parent.allowsIndependentEvaluation else { return false }
      guard isTargetOfReference else { return true }
      return evaluation.map { document.evaluation?.isInSameDocument(as: $0) == true } == true
        || !Self.hasCustomVocabulary(evaluation)
    }

    private static func hasCustomVocabulary(_ evaluation: SchemaEvaluation?) -> Bool {
      evaluation.map { hasCustomVocabulary($0.schema) } ?? true
    }

    static func hasCustomVocabulary(_ value: JSONValue) -> Bool {
      containsScopeKeyword(value) { keyword, value in
        keyword == "$vocabulary"
          || (keyword == "$schema" && value != .string(Dialect.draft2020_12.rawValue))
      }
    }

    /// The schema of a type that a reference has led to.
    @available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
    func schema<T: Schemable>(of type: T.Type) -> T.Schema { document.schema(of: type) }
  }

  /// What is the same everywhere in a document.
  private final class Document: Sendable {
    /// The evaluation of the whole document, if the root schema is one.
    let evaluation: SchemaEvaluation?
    let context: Context
    let rootSchema: JSONValue
    /// The schemas of types that references have led to, by type. Recursive types would otherwise
    /// build theirs for each value.
    private let schemas = SharedInstances()

    init(evaluation: SchemaEvaluation?, context: Context, rootSchema: JSONValue) {
      self.evaluation = evaluation
      self.context = context
      self.rootSchema = rootSchema
    }

    @available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
    func schema<T: Schemable>(of type: T.Type) -> T.Schema {
      let id = ObjectIdentifier(type)
      if let known = schemas[id] {
        // Casting an existential would take longer than parsing many values.
        return unsafeDowncast(known, to: SharedSchema<T.Schema>.self).schema
      }
      let schema = T.schema
      schemas[id] = SharedSchema(schema)
      return schema
    }
  }

  /// Components aren't `Sendable`, but these are only read, and only while parsing one document.
  private final class SharedSchema<Schema>: @unchecked Sendable {
    let schema: Schema

    init(_ schema: Schema) { self.schema = schema }
  }

  @TaskLocal static var current: State?

  struct PropertyLocation: Sendable {
    let keyword: String
    let instanceKey: JSONKey
  }

  @TaskLocal static var propertyLocation: PropertyLocation?

  /// Parses a value with the root component of a document.
  ///
  /// Components that check for a scope themselves first don't have to look up the types of the
  /// closure for every value inside the document.
  static func withRoot<Component: JSONSchemaComponent, Result>(
    _ component: Component,
    value: JSONValue,
    operation: () -> Result
  ) -> Result {
    guard current == nil else { return operation() }
    let schema = DefinitionCache.schema(definedBy: component.schemaValue.value)
    return $current.withValue(
      State(evaluation: schema.evaluate(value), context: schema.context),
      operation: operation
    )
  }

  /// Parses the instance or a part of it with a component whose schema is in the value of a keyword.
  static func parse<Component: JSONSchemaComponent>(
    _ component: Component,
    value: JSONValue,
    keyword: String,
    at member: JSONPointer.Component? = nil,
    appliedTo part: JSONPointer.Component? = nil
  ) -> Parsed<Component.Output, ParseIssue> {
    guard !isIndependentOfScope(Component.self), let current else { return component.parse(value) }
    return parse(
      component,
      value: value,
      keyword: keyword,
      at: member,
      appliedTo: part,
      in: current
    )
  }

  // Inlining this would look up its types even if it isn't needed.
  @inline(never)
  private static func parse<Component: JSONSchemaComponent>(
    _ component: Component,
    value: JSONValue,
    keyword: String,
    at member: JSONPointer.Component?,
    appliedTo part: JSONPointer.Component?,
    in current: State
  ) -> Parsed<Component.Output, ParseIssue> {
    let child = current.evaluation?
      .child(of: keyword, at: member, appliedTo: part, instance: value)
    return $current.withValue(current.descending(to: child)) {
      guard propertyLocation != nil else { return component.parse(value) }
      return $propertyLocation.withValue(nil) { component.parse(value) }
    }
  }

  /// Whether components of a type never ask for the scope, as most values in a document.
  private static func isIndependentOfScope(_ component: Any.Type) -> Bool {
    component == JSONString.self || component == JSONInteger.self || component == JSONNumber.self
      || component == JSONBoolean.self || component == JSONNull.self
  }

  static func parseBranch<Component: JSONSchemaComponent>(
    _ component: Component,
    value: JSONValue,
    keyword: String,
    index: Int? = nil,
    composition: JSONComposition
  ) -> Result<Parsed<Component.Output, ParseIssue>, ParseIssue> {
    switch branchEvaluation(
      component,
      value: value,
      keyword: keyword,
      index: index,
      composition: composition
    ) {
    case .failure(let error): return .failure(error)
    case .success(let evaluation):
      if let failure = evaluation.failure {
        return .success(.error(.runtimeValidationIssue(failure)))
      }
      return .success(
        $current.withValue(current?.descending(to: evaluation)) { component.parse(value) }
      )
    }
  }

  static func branchEvaluation<Component: JSONSchemaComponent>(
    _ component: Component,
    value: JSONValue,
    keyword: String,
    index: Int? = nil,
    composition: JSONComposition
  ) -> Result<SchemaEvaluation, ParseIssue> {
    // Retained components still contain the references rewritten during document finalization.
    let matchingSchema: JSONValue
    do {
      matchingSchema =
        try SchemaDocumentScope.current?.resolvedSchema(component.schemaValue.value)
        ?? component.schemaValue.value
    } catch {
      return .failure(
        .compositionFailure(
          type: composition,
          reason: "document schema resolution failed: \(error)",
          nestedErrors: []
        )
      )
    }
    if let evaluation = current?.evaluation?
      .child(
        of: keyword,
        at: index.map(JSONPointer.Component.index),
        instance: value,
        schema: matchingSchema
      )
    {
      return .success(evaluation)
    }
    // Type-erased projections and flatMap can parse a different schema shape.
    // Only context-independent schemas may be evaluated outside their recorded scope.
    if let current, current.allowsIndependentEvaluation,
      !State.hasCustomVocabulary(component.schemaValue.value),
      !containsReference(component.schemaValue.value)
    {
      return .success(
        component.definition(context: current.context.independentContext()).evaluate(value)
      )
    }
    return .failure(
      .compositionFailure(
        type: composition,
        reason:
          "branch validation is unavailable in the enclosing schema; referenced or custom-vocabulary projections require matching schema structure",
        nestedErrors: []
      )
    )
  }

  static func containsReference(_ value: JSONValue) -> Bool {
    containsScopeKeyword(value) { keyword, _ in
      keyword == "$ref" || keyword == "$dynamicRef"
    }
  }

  private static func containsScopeKeyword(
    _ value: JSONValue,
    matching predicate: (String, JSONValue) -> Bool
  ) -> Bool {
    switch value {
    case .object(let object):
      if object.contains(where: { predicate($0.key.rawValue, $0.value) }) { return true }
      return object.contains { keyword, value in
        switch keyword {
        case "$recursiveRef", "$recursiveAnchor":
          return false
        case "$defs", "definitions", "properties", "patternProperties", "dependentSchemas",
          "dependencies":
          // Map entry names are not keywords, even when named $recursiveRef or $recursiveAnchor.
          if let entries = value.object {
            return entries.values.contains { containsScopeKeyword($0, matching: predicate) }
          }
        case "allOf", "anyOf", "oneOf", "prefixItems":
          return value.array?.contains { containsScopeKeyword($0, matching: predicate) } ?? false
        case "additionalProperties", "unevaluatedProperties", "items", "unevaluatedItems",
          "contains", "propertyNames", "not", "if", "then", "else", "contentSchema":
          return containsScopeKeyword(value, matching: predicate)
        default: break
        }
        // Instance data in const, enum, defaults, examples and extensions is not a schema.
        return false
      }
    case .array(let values):
      return values.contains { containsScopeKeyword($0, matching: predicate) }
    default: return false
    }
  }

  static func parseReference<Component: JSONSchemaComponent>(
    _ component: Component,
    value: JSONValue,
    keyword: String,
    referenceSchema: SchemaValue,
    documentContext: SchemaDocumentContext? = nil
  ) -> Parsed<Component.Output, ParseIssue> {
    guard let current else { return component.parse(value) }
    let matchingSchema: JSONValue
    do {
      matchingSchema =
        try SchemaDocumentScope.current?.resolvedSchema(referenceSchema.value)
        ?? referenceSchema.value
    } catch {
      return .error(
        .compositionFailure(
          type: .allOf,
          reason: "document schema resolution failed: \(error)",
          nestedErrors: []
        )
      )
    }
    let target: SchemaEvaluation?
    if let source = current.evaluation,
      source.schema == matchingSchema
        || documentContext?
          .matchesReference(
            source: source.schema,
            referenceSchema: referenceSchema,
            rootSchema: current.rootSchema
          ) == true
    {
      if let uri = referenceSchema[keyword]?.string,
        SchemaDocumentScope.current?.isInlined(uri) == true
      {
        // An inlined reference is evaluated directly at its use site.
        return component.parse(value)
      }
      target = source.target(of: keyword, instance: value)
    } else {
      target = nil
    }
    // An unmatched reference cannot lend a detached context to nested compositions.
    return $current.withValue(current.descending(to: target, throughReference: true)) {
      component.parse(value)
    }
  }
}
