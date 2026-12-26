import Foundation
import JSONSchema

/// A component for use in ``JSONSchemaBuilder`` to build, annotate, and validate schemas.
public protocol JSONSchemaComponent<Output> {
  associatedtype Output

  var schemaValue: SchemaValue { get set }

  /// Parse a JSON instance into a Swift type using the schema.
  /// - Parameter value: The value (aka instance or document) to validate.
  /// - Returns: A validated output or error messages.
  func parse(_ value: JSONValue) -> Parsed<Output, ParseIssue>

  /// Does the same as ``parse(_:)`` for a part of a document, but leaves issues in the parser.
  ///
  /// This is how the library calls components. Others only have to implement ``parse(_:)``.
  @_documentation(visibility: internal)
  func output(
    of value: JSONValue,
    with parser: inout ComponentParser
  ) throws(ComponentFailure) -> Output
}

extension JSONSchemaComponent {
  public func definition(context: Context = .init(dialect: .draft2020_12)) -> Schema {
    Schema(definedBy: schemaValue.value, context: context)
  }

  public func parse(
    instance: String
  ) throws -> Parsed<Output, ParseIssue> {
    parse(try JSONValue.parse(instance))
  }

  /// Compatibility path for custom Foundation decoder strategies. Numeric
  /// precision and source spelling are not guaranteed by `JSONDecoder`.
  @available(*, deprecated, message: "Use parse(instance:) for lossless JSON number parsing.")
  public func parse(
    instance: String,
    decoder: JSONDecoder
  ) throws -> Parsed<Output, ParseIssue> {
    let value = try decoder.decode(JSONValue.self, from: Data(instance.utf8))
    return parse(value)
  }

  public func parseAndValidate(
    instance: String,
    validationContext: Context = .init(dialect: .draft2020_12)
  ) throws(ParseAndValidateIssue) -> Output {
    let value: JSONValue
    do {
      value = try JSONValue.parse(instance)
    } catch {
      throw .decodingFailed(error)
    }
    return try parseAndValidate(value, validationContext: validationContext)
  }

  @available(
    *,
    deprecated,
    message: "Use parseAndValidate(instance:) for lossless JSON number parsing."
  )
  public func parseAndValidate(
    instance: String,
    decoder: JSONDecoder,
    validationContext: Context = .init(dialect: .draft2020_12)
  ) throws(ParseAndValidateIssue) -> Output {
    let value: JSONValue
    do {
      value = try decoder.decode(JSONValue.self, from: Data(instance.utf8))
    } catch {
      throw .decodingFailed(error)
    }
    return try parseAndValidate(value, validationContext: validationContext)
  }

  public func parseAndValidate(
    _ value: JSONValue,
    validationContext: Context = .init(dialect: .draft2020_12)
  ) throws(ParseAndValidateIssue) -> Output {
    let schema =
      validationContext.isDefault
      ? DefinitionCache.schema(definedBy: schemaValue.value)
      : definition(context: validationContext.independentContext())
    let evaluation = schema.evaluate(value)
    var parser = ComponentParser(scope: ParsingScope(evaluation: evaluation))
    let output: Output
    do throws(ComponentFailure) {
      output = try self.output(of: value, with: &parser)
    } catch {
      // Custom parsers can reject values accepted by the JSON schema.
      guard let failure = evaluation.failure else { throw .parsingFailed(parser.issues) }
      throw .parsingAndValidationFailed(parser.issues, failure)
    }
    if let failure = evaluation.failure { throw .validationFailed(failure) }
    return output
  }
}

public indirect enum ParseAndValidateIssue: Error {
  case decodingFailed(Error)
  case parsingFailed([ParseIssue])
  case validationFailed(ValidationResult)
  case parsingAndValidationFailed([ParseIssue], ValidationResult)
}
