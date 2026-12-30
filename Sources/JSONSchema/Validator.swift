import Foundation

/// A reusable validator prepared from a schema and an isolated set of documents.
///
/// Compilation and validation are separate operations. The validator is safe
/// to share between tasks; callers do not need to isolate it to an actor.
/// Validation is synchronous because the documents supplied during preparation
/// are the only external inputs. No network requests are performed.
///
/// References that are not reached during evaluation do not make compilation
/// fail. Use the full validation result to inspect unresolved-reference
/// diagnostics. The existing evaluator reports these as validation errors.
public struct Validator: Sendable {
  private let schema: Schema
  private let referenceDecisionPlan: StaticReferenceDecisionPlan?
  var hasPreparedDecisionPlan: Bool {
    schema.preparedDecisionPlan != nil || referenceDecisionPlan != nil
  }

  /// Prepares a reusable validator without borrowing a caller's mutable context.
  public static func compile(
    _ rawSchema: JSONValue,
    dialect: Dialect = .draft2020_12,
    remoteSchemas: [String: JSONValue] = [:],
    formatValidators: [any FormatValidator] = [],
    baseURI: URL = URL(string: "https://swift-json-schema.invalid/in-memory")!
  ) throws(SchemaIssue) -> Self {
    let schema = try Schema(
      rawSchema: rawSchema,
      context: .init(
        dialect: dialect,
        remoteSchema: remoteSchemas,
        formatValidators: formatValidators,
        preparesDecisionPlan: dialect == .draft2020_12
      ),
      baseURI: baseURI
    )
    let graph =
      dialect == .draft2020_12 && remoteSchemas.isEmpty && formatValidators.isEmpty
      ? StaticReferenceDecisionPlan(schema: schema, baseURI: baseURI) : nil
    return Self(schema: schema, referenceDecisionPlan: graph)
  }

  /// Parses lossless JSON text and prepares a reusable validator.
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

  /// Returns false for both constraint mismatches and incomplete evaluations.
  /// Use `validate(_:at:)` when you need to distinguish them or read diagnostics.
  public func isValid(_ instance: JSONValue) -> Bool {
    schema.preparedDecisionPlan?.accepts(instance)
      ?? referenceDecisionPlan?.accepts(instance)
      ?? validate(instance).isValid
  }

  /// Computes a result containing the errors and annotations for this evaluation.
  public func validate(
    _ instance: JSONValue,
    at location: JSONPointer = .init()
  ) -> ValidationResult {
    schema.validate(instance, at: location)
  }

  /// Validates and renders the selected specification output.
  public func validate(
    _ instance: JSONValue,
    at location: JSONPointer = .init(),
    output configuration: ValidationOutputConfiguration
  ) throws -> JSONValue {
    try validate(instance, at: location).renderedOutput(configuration: configuration)
  }
}
