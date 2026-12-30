import Foundation

/// A reusable validator prepared from a schema and an isolated set of documents.
///
/// Compilation and validation are separate operations. The validator is safe
/// to share between tasks; callers do not need to isolate it to an actor.
/// Validation is synchronous. The library does not retrieve additional
/// external documents during validation. Application-provided format validators
/// remain responsible for their own behavior and concurrency safety.
///
/// Compilation is not meta-schema validation. References that are not reached
/// during evaluation do not make compilation fail. Use the full validation
/// result to inspect unresolved-reference diagnostics; the evaluator reports
/// these as validation errors.
public struct Validator: Sendable {
  private let schema: Schema
  private let referenceDecisionPlan: StaticReferenceDecisionPlan?
  private let diagnosticGraph: PreparedDiagnosticGraph?

  /// Internal admission observation, not a promise about executor internals
  /// or caller-provided code.
  var hasLockFreeDiagnostics: Bool { diagnosticGraph != nil }

  var hasBoundReferenceDiagnostics: Bool { diagnosticGraph?.hasBoundReferences == true }

  #if DEBUG
    var preparedRootIdentityForTests: PreparedResourceIdentity? {
      schema.context.preparedResourceIdentity
    }
  #endif

  var hasPreparedDecisionPlan: Bool {
    schema.preparedDecisionPlan != nil || referenceDecisionPlan != nil
  }

  /// Prepares a reusable validator without borrowing a caller's mutable context.
  ///
  /// `dialect` is the fallback when the root does not declare a recognized
  /// `$schema`. Supply external documents by absolute, fragment-free URI.
  /// Format validator names must be unique and stable.
  ///
  /// - Throws: ``SchemaIssue`` if preparation rejects the schema or configuration.
  /// - SeeAlso: ``validateAgainstMetaSchema()`` for an explicit schema check.
  public static func compile(
    _ rawSchema: JSONValue,
    dialect: Dialect = .draft2020_12,
    remoteSchemas: [String: JSONValue] = [:],
    formatValidators: [any FormatValidator] = [],
    baseURI: URL = URL(string: "https://swift-json-schema.invalid/in-memory")!
  ) throws(SchemaIssue) -> Self {
    try checkCompilationInputs(rawSchema, formatValidators: formatValidators)
    let schema = try Schema(
      rawSchema: rawSchema,
      context: .init(
        dialect: dialect,
        remoteSchema: remoteSchemas,
        formatValidators: formatValidators,
        preparesDecisionPlan: true,
        collectsResourceIdentities: true
      ),
      baseURI: baseURI
    )
    schema.context.preindexSuppliedDocuments()
    let graph =
      schema.preparedDecisionPlan == nil && remoteSchemas.isEmpty && formatValidators.isEmpty
      ? StaticReferenceDecisionPlan(schema: schema, baseURI: baseURI) : nil
    let diagnosticGraph: PreparedDiagnosticGraph?
    if let graph {
      diagnosticGraph = graph.diagnostics
    } else if schema.preparedDecisionPlan != nil
      || PreparedDiagnosticGraph.isReferenceFree(rawSchema)
    {
      diagnosticGraph = PreparedDiagnosticGraph(root: schema)
    } else if remoteSchemas.isEmpty && formatValidators.isEmpty,
      let localGraph = PreparedLocalReferenceGraph.prepare(schema: schema, baseURI: baseURI)
    {
      diagnosticGraph = localGraph
    } else if formatValidators.isEmpty,
      let resourceGraph = PreparedResourceReferenceGraph.prepare(
        schema: schema,
        baseURI: baseURI,
        remoteSchemas: remoteSchemas
      )
    {
      diagnosticGraph = resourceGraph
    } else {
      diagnosticGraph = nil
      schema.context.discardDiagnosticLocationRequests()
    }
    return Self(
      schema: diagnosticGraph?.rootSchema ?? schema,
      referenceDecisionPlan: graph,
      diagnosticGraph: diagnosticGraph
    )
  }

  /// Parses lossless JSON text and prepares a reusable validator.
  ///
  /// - Throws: `JSONParseError` for malformed JSON, or ``SchemaIssue`` for
  ///   rejected schema preparation or configuration.
  public static func compile(
    schemaText: String,
    dialect: Dialect = .draft2020_12,
    remoteSchemas: [String: JSONValue] = [:],
    formatValidators: [any FormatValidator] = [],
    baseURI: URL = URL(string: "https://swift-json-schema.invalid/in-memory")!
  ) throws -> Self {
    try compile(
      JSONValue.parse(schemaText),
      dialect: dialect,
      remoteSchemas: remoteSchemas,
      formatValidators: formatValidators,
      baseURI: baseURI
    )
  }

  // Do inexpensive input checks before allocating a Context or starting any
  // caller-supplied retrieval. The legacy Context initializer is nonthrowing;
  // its format registry expects unique names.
  static func checkCompilationInputs(
    _ rawSchema: JSONValue,
    formatValidators: [any FormatValidator]
  ) throws(SchemaIssue) {
    switch rawSchema {
    case .boolean, .object: break
    default: throw .schemaShouldBeBooleanOrObject
    }
    var names = Set<String>()
    for validator in formatValidators {
      let name = validator.formatName
      guard names.insert(name).inserted else { throw .duplicateFormatName(name) }
    }
  }

  /// Returns false for both constraint mismatches and incomplete evaluations.
  /// Use `validate(_:at:)` when you need to distinguish them or read diagnostics.
  public func isValid(_ instance: JSONValue) -> Bool {
    schema.preparedDecisionPlan?.accepts(instance)
      ?? referenceDecisionPlan?.accepts(instance)
      ?? validate(instance).isValid
  }

  /// Parses an instance as lossless JSON text and returns its validity.
  ///
  /// Unlike `isValid("42")`, which validates a JSON string value, this
  /// overload parses `"42"` as a JSON number. Malformed JSON throws rather
  /// than returning false.
  public func isValid(instanceText: String) throws -> Bool {
    isValid(try JSONValue.parse(instanceText))
  }

  /// Computes a result containing the errors and annotations for this evaluation.
  public func validate(
    _ instance: JSONValue,
    at location: JSONPointer = .init()
  ) -> ValidationResult {
    if diagnosticGraph == nil && Context.preparedDiagnostics == nil {
      return schema.validate(instance, at: location)
    }
    return Context.$preparedDiagnostics.withValue(diagnosticGraph) {
      schema.validate(instance, at: location)
    }
  }

  /// Parses an instance as lossless JSON text before computing diagnostics.
  ///
  /// A constraint mismatch (or incomplete evaluation) is returned in the
  /// result. Malformed JSON throws `JSONParseError`.
  public func validate(
    instanceText: String,
    at location: JSONPointer = .init()
  ) throws -> ValidationResult {
    validate(try JSONValue.parse(instanceText), at: location)
  }

  /// Validates and renders the selected specification output.
  public func validate(
    _ instance: JSONValue,
    at location: JSONPointer = .init(),
    output configuration: ValidationOutputConfiguration
  ) throws -> JSONValue {
    try validate(instance, at: location).renderedOutput(configuration: configuration)
  }

  /// Parses an instance as lossless JSON text before rendering diagnostics.
  public func validate(
    instanceText: String,
    at location: JSONPointer = .init(),
    output configuration: ValidationOutputConfiguration
  ) throws -> JSONValue {
    try validate(JSONValue.parse(instanceText), at: location, output: configuration)
  }

  /// Checks the original schema against the effective dialect's bundled
  /// meta-schema. Successful compilation alone does not assert this check.
  ///
  /// This is the same explicit check as ``Schema/validateAgainstMetaSchema()``,
  /// not validation against an arbitrary custom meta-schema.
  public func validateAgainstMetaSchema() throws -> ValidationResult {
    try schema.validateAgainstMetaSchema()
  }
}
