import Foundation

public struct Schema: ValidatableSchema {
  /// A single object, because every result retains it and threads compete for its reference count.
  private final class Storage: Sendable {
    let schema: CompiledSchema
    /// Keeps the storage that the compiled schema borrows alive, unless this schema is cached in
    /// it.
    let context: Context
    /// The context as the compiled schema knows it, which evaluations don't retain either.
    let evaluationContext: Unmanaged<Context>
    /// Whether results can evaluate an instance again to describe the outcome.
    let isRepeatable: Bool
    /// The risks that are certain not to affect evaluations.
    let excludedRisks: EvaluationRisks
    /// The version of the context's anchors when it was created.
    let anchorVersion: Int
    /// Whether references that are only a fragment lead into the schema.
    let isIdentified: Bool
    /// Where earlier evaluations found references to lead, unless all of them are connected.
    let references: LockIsolated<ResolvedReferences>?

    init(schema: CompiledSchema, context: Context, linker: ReferenceLinker?) {
      self.schema = schema
      self.context = context
      self.evaluationContext = Unmanaged.passUnretained(schema.context)
      self.isRepeatable = context.hasOnlyDefaultFormatValidators
      self.excludedRisks = linker?.excludedRisks ?? []
      self.anchorVersion = context.dynamicAnchorVersion
      self.isIdentified = linker?.isIdentified ?? false
      self.references =
        linker?.isComplete == true || !context.hasReferences
        ? nil : LockIsolated(ResolvedReferences())
    }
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
    let document = context.registerDocument(
      rawSchema,
      at: resource.url,
      declaredDialect: location.isRoot
        ? rawSchema.object?[Keywords.SchemaKeyword.name]?.string.flatMap(Dialect.init(uri:)) : nil
    )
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

  /// Each call is an independent evaluation, including calls made reentrantly by a custom format
  /// validator.
  public func validate(_ instance: JSONValue, at location: JSONPointer) -> ValidationResult {
    // Few callers look at errors and annotations, and evaluating an instance takes much less time
    // than describing the outcome. So that is left to the result, unless evaluating the instance
    // again might not lead to the same outcome.
    validate(instance, at: location, isRecording: !storage.isRepeatable)
  }

  /// Validates an instance and records what the errors and annotations need if they are going to be
  /// read anyway.
  func validate(
    _ instance: JSONValue,
    at location: JSONPointer,
    isRecording: Bool
  ) -> ValidationResult {
    var evaluation = Evaluation(isRecording: isRecording, excluding: storage.excludedRisks)
    var outcome = evaluate(instance, with: schema, in: &evaluation)
    if evaluation.isUndecided {
      evaluation = Evaluation(isRecording: true)
      outcome = evaluate(instance, with: schema, in: &evaluation)
    } else if outcome == .invalid, let references = storage.references,
      evaluation.resolvedReferences.areSelfContained == nil
    {
      let areSelfContained = hasSelfContainedReferences
      references.withLock { $0.areSelfContained = areSelfContained }
    }
    return ValidationResult(
      EvaluationReport(
        root: self,
        schema: schema,
        instance: instance,
        rootLocation: location,
        instanceLocation: location,
        anchorVersion: evaluation.dynamicScope.anchorVersion,
        log: evaluation.isRecording ? evaluation.log(endingWith: outcome) : nil
      ),
      outcome: outcome
    )
  }

  private var hasSelfContainedReferences: Bool {
    storage.isIdentified
      && ReferenceSurvey(
        document: rawSchema,
        resource: schema.resource,
        context: schema.context
      )
      .isSelfContained
  }

  // MARK: - Evaluation

  // Each of these can also evaluate a part of an instance with a schema that evaluations of this
  // one apply to it. The enclosing schemas are the ones that such an evaluation is in by then.
  //
  // An evaluation gets to the same outcome as another one if it knows the same version of the
  // context's anchors. By default, it knows the ones that there are when it starts.

  /// Whether evaluations have the same result every time.
  var isRepeatable: Bool { storage.isRepeatable }

  /// Whether it matters for evaluations of a subschema which schemas they start inside of.
  var dependsOnDynamicScope: Bool { storage.references != nil }

  /// Whether evaluations are certain to have an outcome.
  func hasCertainOutcome(with schema: CompiledSchema) -> Bool {
    schema.risks.isSubset(of: storage.excludedRisks)
  }

  /// Evaluates an instance and records what a report describes.
  func record(
    _ instance: JSONValue,
    with schema: CompiledSchema,
    inside enclosingSchemas: [CompiledSchema] = [],
    anchorVersion: Int? = nil
  ) -> EvaluationLog {
    var evaluation = Evaluation(isRecording: true)
    let outcome = evaluate(
      instance,
      with: schema,
      inside: enclosingSchemas,
      anchorVersion: anchorVersion,
      in: &evaluation
    )
    return evaluation.log(endingWith: outcome)
  }

  /// Evaluates an instance and only finds out about the outcome, but tells an incomplete evaluation
  /// from an invalid instance. Returns `nil` if only an evaluation that records everything can do
  /// that.
  func decide(
    _ instance: JSONValue,
    with schema: CompiledSchema,
    inside enclosingSchemas: [CompiledSchema] = [],
    anchorVersion: Int? = nil
  ) -> (outcome: Evaluation.Outcome, anchorVersion: Int)? {
    var evaluation = Evaluation(isRecording: false, excluding: storage.excludedRisks)
    let outcome = evaluation.attempt {
      evaluate(
        instance,
        with: schema,
        inside: enclosingSchemas,
        anchorVersion: anchorVersion,
        in: &$0
      )
    }
    return evaluation.isUndecided ? nil : (outcome, evaluation.dynamicScope.anchorVersion)
  }

  /// Finds the schema that a reference leads to, which the context keeps alive.
  func target(
    of keyword: any Keyword.Type,
    in schema: CompiledSchema,
    inside enclosingSchemas: [CompiledSchema] = [],
    anchorVersion: Int? = nil
  ) -> Unmanaged<CompiledSchema>? {
    var evaluation = Evaluation(isRecording: true)
    return prepare(
      &evaluation,
      inside: enclosingSchemas + [schema],
      anchorVersion: anchorVersion
    ) {
      schema.target(of: keyword, in: &$0)
    }
  }

  func evaluate(
    _ instance: JSONValue,
    with schema: CompiledSchema,
    inside enclosingSchemas: [CompiledSchema] = [],
    anchorVersion: Int? = nil,
    in evaluation: inout Evaluation
  ) -> Evaluation.Outcome {
    prepare(&evaluation, inside: enclosingSchemas, anchorVersion: anchorVersion) {
      schema.evaluate(instance, in: &$0)
    }
  }

  /// Shares what evaluations find out about references.
  private func prepare<Result>(
    _ evaluation: inout Evaluation,
    inside enclosingSchemas: [CompiledSchema],
    anchorVersion: Int?,
    _ body: (inout Evaluation) -> Result
  ) -> Result {
    withExtendedLifetime(storage) {
      guard let sharedReferences = storage.references else {
        evaluation.dynamicScope = DynamicScope(
          context: storage.evaluationContext,
          anchorVersion: storage.anchorVersion
        )
        for schema in enclosingSchemas { _ = evaluation.dynamicScope.enter(schema) }
        return body(&evaluation)
      }

      evaluation.isRepetition = anchorVersion != nil
      evaluation.resolvedReferences = sharedReferences.read { $0 }
      let knownChangeCount = evaluation.resolvedReferences.changeCount
      evaluation.dynamicScope = DynamicScope(
        context: storage.evaluationContext,
        // Only asking for it now makes sure that it includes the anchors of the known targets.
        anchorVersion: anchorVersion
          ?? storage.evaluationContext._withUnsafeGuaranteedRef { $0.dynamicAnchorVersion }
      )
      for schema in enclosingSchemas { _ = evaluation.dynamicScope.enter(schema) }
      // Following a reference can load a document or make anchors known, which others may need.
      // Errors also have to be about what the references meant when the instance was validated.
      if evaluation.resolvedReferences.areSelfContained != true {
        evaluation.continueAfterFailures()
      }
      let result = body(&evaluation)

      let references = evaluation.resolvedReferences
      if references.changeCount > knownChangeCount {
        sharedReferences.withLock {
          guard $0.changeCount < references.changeCount else { return }
          let areSelfContained = $0.areSelfContained
          $0 = references
          $0.areSelfContained = areSelfContained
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
