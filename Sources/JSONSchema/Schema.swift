import Foundation

public struct Schema: ValidatableSchema {
  /// A single object, because every result retains it and threads compete for its reference count.
  private final class Storage: Sendable {
    let schema: CompiledSchema
    /// Keeps the storage that the compiled schema borrows alive, unless this schema is cached in
    /// it.
    let context: Context
    /// Whether results can evaluate an instance again to describe the outcome.
    let isRepeatable: Bool
    /// The risks that are certain not to affect evaluations.
    let excludedRisks: EvaluationRisks
    /// The anchors that evaluations know from the start.
    let anchorVersion: Int
    /// What earlier evaluations found out, unless there are no references to find out about.
    let knowledge: LockIsolated<Knowledge>?

    init(schema: CompiledSchema, context: Context, linker: ReferenceLinker?) {
      self.schema = schema
      self.context = context
      self.isRepeatable = context.hasOnlyPureFormatValidators
      self.excludedRisks = linker?.excludedRisks ?? []
      self.anchorVersion = context.dynamicAnchorVersion
      self.knowledge =
        linker?.isComplete == true || !context.hasReferences
        ? nil : LockIsolated(Knowledge(anchorVersion: anchorVersion))
    }
  }

  private struct Knowledge: Sendable {
    /// The version of the context's anchors that includes those of the known targets.
    var anchorVersion: Int
    var references = ResolvedReferences()
  }

  private let storage: Storage

  var schema: CompiledSchema { storage.schema }
  package var context: Context { storage.context }

  /// The base URI of schemas that don't come from anywhere else.
  @usableFromInline
  static let inMemoryURI = URL(string: "https://swift-json-schema.invalid/in-memory")!

  package var rawSchema: JSONValue { schema.rawSchema }
  var location: JSONPointer { schema.location }
  var documentURL: URL { schema.documentURL }

  public init(
    rawSchema: JSONValue,
    location: JSONPointer = .init(),
    context: Context,
    baseURI: URL = Schema.inMemoryURI
  ) throws(SchemaIssue) {
    let resource = SchemaResource(uri: baseURI)
    let document = context.registerDocument(rawSchema, at: resource.url)
    let linker = document != nil && location.isRoot ? ReferenceLinker() : nil
    let schema = try CompiledSchema(
      rawSchema,
      at: .root(location),
      in: resource,
      context: context.borrowing(),
      linker: linker
    )
    if let document, let linker {
      linker.finish(document, compiledAs: schema)
      // References from elsewhere find the parts of the document here instead of compiling them.
      document.setCompiledSchema(schema)
    }
    self.init(schema: schema, context: context, linker: linker)
  }

  public init(
    instance: String,
    dialect: Dialect = .draft2020_12,
    remoteSchemas: [String: JSONValue] = [:],
    formatValidators: [any FormatValidator] = []
  ) throws {
    try self.init(
      rawSchema: JSONValue.parse(instance),
      context: .init(
        dialect: dialect,
        remoteSchema: remoteSchemas,
        formatValidators: formatValidators
      )
    )
  }

  @available(*, deprecated, message: "Omit decoder: to preserve JSON number precision.")
  public init(
    instance: String,
    dialect: Dialect = .draft2020_12,
    decoder: JSONDecoder,
    remoteSchemas: [String: JSONValue] = [:],
    formatValidators: [any FormatValidator] = []
  ) throws {
    let value = try decoder.decode(JSONValue.self, from: Data(instance.utf8))
    try self.init(
      rawSchema: value,
      context: .init(
        dialect: dialect,
        remoteSchema: remoteSchemas,
        formatValidators: formatValidators
      )
    )
  }

  init(schema: CompiledSchema, context: Context, linker: ReferenceLinker? = nil) {
    storage = Storage(schema: schema, context: context, linker: linker)
  }

  /// Creates a schema that accepts everything or nothing.
  package init(accepting isValid: Bool, context: Context = Context(dialect: .draft2020_12)) {
    let schema = CompiledSchema(
      accepting: isValid,
      at: .root(.init()),
      in: SchemaResource(uri: Self.inMemoryURI),
      context: context.borrowing()
    )
    self.init(schema: schema, context: context)
  }

  func cached(in owner: Context) -> Schema {
    guard context.sharesStorage(with: owner) else { return self }
    return Schema(schema: schema, context: context.borrowing())
  }

  func retainingContext() -> Schema {
    Schema(schema: schema, context: context.retaining())
  }

  /// Each call is an independent evaluation, including calls made reentrantly by a custom format
  /// validator.
  public func validate(_ instance: JSONValue, at location: JSONPointer) -> ValidationResult {
    // Few callers look at errors and annotations, and evaluating an instance takes much less time
    // than describing the outcome. So that is left to the result, unless a format validator might
    // give another answer by then.
    var evaluation = Evaluation(
      isRecording: !storage.isRepeatable,
      excluding: storage.excludedRisks
    )
    let outcome = evaluate(instance, in: &evaluation)
    return ValidationResult(
      EvaluationReport(
        root: self,
        schema: schema,
        instance: instance,
        rootLocation: location,
        instanceLocation: location,
        log: evaluation.isRecording ? evaluation.log(endingWith: outcome) : nil
      ),
      outcome: outcome
    )
  }

  // MARK: - Evaluation

  // Each of these can also evaluate a part of an instance with a schema that evaluations of this
  // one apply to it. The enclosing schemas are the ones that such an evaluation is in by then.

  /// Whether evaluations have the same result every time.
  var isRepeatable: Bool { storage.isRepeatable }

  /// Whether it matters for evaluations of a subschema which schemas they start inside of.
  var dependsOnDynamicScope: Bool {
    storage.knowledge != nil && context.dynamicAnchorVersion > 0
  }

  /// Whether evaluations are certain to have an outcome.
  func hasCertainOutcome(with schema: CompiledSchema) -> Bool {
    schema.risks.isSubset(of: storage.excludedRisks)
  }

  /// Evaluates an instance and records what a report describes.
  func record(
    _ instance: JSONValue,
    with schema: CompiledSchema,
    inside enclosingSchemas: [CompiledSchema] = []
  ) -> EvaluationLog {
    var evaluation = Evaluation(isRecording: true)
    let outcome = evaluate(instance, with: schema, inside: enclosingSchemas, in: &evaluation)
    return evaluation.log(endingWith: outcome)
  }

  /// Evaluates an instance and only finds out about the outcome, but tells an incomplete evaluation
  /// from an invalid instance.
  func decide(
    _ instance: JSONValue,
    with schema: CompiledSchema,
    inside enclosingSchemas: [CompiledSchema] = []
  ) -> Evaluation.Outcome {
    var evaluation = Evaluation(isRecording: false, excluding: storage.excludedRisks)
    return evaluation.attempt {
      evaluate(instance, with: schema, inside: enclosingSchemas, in: &$0)
    }
  }

  /// Finds the schema that a reference leads to, which the context keeps alive.
  func target(
    of keyword: any Keyword.Type,
    in schema: CompiledSchema,
    inside enclosingSchemas: [CompiledSchema] = []
  ) -> Unmanaged<CompiledSchema>? {
    var evaluation = Evaluation(isRecording: false)
    return prepare(&evaluation, inside: enclosingSchemas + [schema]) {
      schema.target(of: keyword, in: &$0)
    }
  }

  private func evaluate(
    _ instance: JSONValue,
    in evaluation: inout Evaluation
  ) -> Evaluation.Outcome {
    evaluate(instance, with: schema, in: &evaluation)
  }

  func evaluate(
    _ instance: JSONValue,
    with schema: CompiledSchema,
    inside enclosingSchemas: [CompiledSchema] = [],
    in evaluation: inout Evaluation
  ) -> Evaluation.Outcome {
    prepare(&evaluation, inside: enclosingSchemas) { schema.evaluate(instance, in: &$0) }
  }

  /// Shares what evaluations find out about references.
  private func prepare<Result>(
    _ evaluation: inout Evaluation,
    inside enclosingSchemas: [CompiledSchema],
    _ body: (inout Evaluation) -> Result
  ) -> Result {
    withExtendedLifetime(storage) {
      guard let sharedKnowledge = storage.knowledge else {
        evaluation.dynamicScope = DynamicScope(
          context: storage.schema.context,
          anchorVersion: storage.anchorVersion
        )
        for schema in enclosingSchemas { _ = evaluation.dynamicScope.enter(schema) }
        return body(&evaluation)
      }

      let knownVersion = sharedKnowledge.withLock {
        evaluation.resolvedReferences = $0.references
        return $0.anchorVersion
      }
      evaluation.dynamicScope = DynamicScope(
        context: storage.schema.context,
        anchorVersion: knownVersion
      )
      for schema in enclosingSchemas { _ = evaluation.dynamicScope.enter(schema) }
      let knownChangeCount = evaluation.resolvedReferences.changeCount
      let result = body(&evaluation)

      let version = evaluation.dynamicScope.anchorVersion
      if evaluation.resolvedReferences.changeCount > knownChangeCount || version > knownVersion {
        let references = evaluation.resolvedReferences
        sharedKnowledge.withLock {
          $0.anchorVersion = max($0.anchorVersion, version)
          if $0.references.changeCount < references.changeCount { $0.references = references }
        }
      }
      return result
    }
  }

  /// Validates this schema against its dialect's meta-schema.
  ///
  /// This method validates the schema's raw JSON representation against the
  /// meta-schema for the dialect used by this schema. The meta-schema is loaded
  /// and compiled the first time.
  ///
  /// - Returns: A `ValidationResult` indicating whether the schema is valid
  ///   according to its meta-schema.
  /// - Throws: An error if the meta-schema cannot be loaded.
  ///
  /// Example:
  /// ```swift
  /// let schema = try Schema(instance: """
  ///   {
  ///     "type": "object",
  ///     "properties": {
  ///       "name": { "type": "string" }
  ///     }
  ///   }
  ///   """)
  /// let result = try schema.validateAgainstMetaSchema()
  /// print(result.isValid) // true
  /// ```
  public func validateAgainstMetaSchema() throws -> ValidationResult {
    try context.dialect.validateSchema(rawSchema)
  }
}
