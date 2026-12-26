import Foundation

public struct Schema: ValidatableSchema {
  /// A single object, because every result retains it and threads compete for its reference count.
  private final class Storage: Sendable {
    let schema: CompiledSchema
    /// Keeps the storage that the compiled schema borrows alive, unless this schema is cached in
    /// it.
    let context: Context
    /// What earlier evaluations found out, unless there are no references to find out about.
    let knowledge: LockIsolated<Knowledge>?

    init(schema: CompiledSchema, context: Context) {
      self.schema = schema
      self.context = context
      self.knowledge =
        context.hasReferences
        ? LockIsolated(Knowledge(anchorVersion: context.dynamicAnchorVersion)) : nil
    }
  }

  private struct Knowledge: Sendable {
    /// The version of the context's anchors that includes those of the known targets.
    var anchorVersion: Int
    var references = ResolvedReferences()
  }

  private let storage: Storage

  var schema: CompiledSchema { storage.schema }
  var context: Context { storage.context }

  /// The base URI of schemas that don't come from anywhere else.
  @usableFromInline
  static let inMemoryURI = URL(string: "https://swift-json-schema.invalid/in-memory")!

  var rawSchema: JSONValue { schema.rawSchema }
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
    let schema = try CompiledSchema(
      rawSchema,
      at: .root(location),
      in: resource,
      context: context.borrowing()
    )
    // References find the parts of the document here instead of compiling them again.
    if location.isRoot { document?.setCompiledSchema(schema) }
    self.init(schema: schema, context: context)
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

  init(schema: CompiledSchema, context: Context) {
    storage = Storage(schema: schema, context: context)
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
    var evaluation = Evaluation()
    let outcome = evaluate(instance, in: &evaluation)
    return ValidationResult(
      EvaluationReport(
        schema: self,
        instance: instance,
        rootLocation: location,
        instanceLocation: location,
        log: evaluation.log
      ),
      outcome: outcome
    )
  }

  func evaluate(_ instance: JSONValue, in evaluation: inout Evaluation) -> Evaluation.Outcome {
    withExtendedLifetime(storage) {
      let context = storage.schema.context
      guard let sharedKnowledge = storage.knowledge else {
        // Without references, anchors don't matter.
        evaluation.dynamicScope = DynamicScope(context: context, anchorVersion: 0)
        return storage.schema.evaluate(instance, in: &evaluation)
      }

      let known = sharedKnowledge.read { $0 }
      evaluation.resolvedReferences = known.references
      evaluation.dynamicScope = DynamicScope(
        context: context,
        anchorVersion: known.anchorVersion
      )
      let outcome = storage.schema.evaluate(instance, in: &evaluation)

      let updated = Knowledge(
        anchorVersion: evaluation.dynamicScope.anchorVersion,
        references: evaluation.resolvedReferences
      )
      if updated.references.count > known.references.count
        || updated.anchorVersion > known.anchorVersion
      {
        sharedKnowledge.withLock {
          $0.anchorVersion = max($0.anchorVersion, updated.anchorVersion)
          if $0.references.count < updated.references.count {
            $0.references = updated.references
          }
        }
      }
      return outcome
    }
  }

  /// Validates this schema against its dialect's meta-schema.
  ///
  /// This method loads the meta-schema for the dialect used by this schema
  /// and validates the schema's raw JSON representation against it.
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
    let metaSchema = try context.dialect.loadMetaSchema()
    return metaSchema.validate(rawSchema)
  }
}
