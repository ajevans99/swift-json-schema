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
}

extension JSONSchemaComponent {
  public func definition(context: Context = .init(dialect: .draft2020_12)) -> Schema {
    do {
      return try Schema(
        rawSchema: schemaValue.value,
        location: .init(),
        context: context
      )
    } catch {
      // If schema construction fails (e.g., vocabulary issues), fall back to a false schema.
      // This conservative default maintains previous behavior.
      return BooleanSchema(
        schemaValue: false,
        location: .init(),
        context: context
      )
      .asSchema()
    }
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
    let context = validationContext.independentContext()
    let evaluation = definition(context: context).evaluate(value)
    return try finishParsing(value, evaluation: evaluation, context: context)
  }

  fileprivate func finishParsing(
    _ value: JSONValue,
    evaluation: SchemaEvaluation,
    context: Context
  ) throws(ParseAndValidateIssue) -> Output {
    let parsingResult = ParsingScope.$current.withValue(
      .init(evaluation: evaluation, context: context)
    ) {
      parse(value)
    }
    let validationResult = evaluation.result
    switch (parsingResult, validationResult.isValid) {
    case (.valid(let output), true):
      return output
    case (.valid, false):
      throw .validationFailed(validationResult)
    case (.invalid(let errors), false):
      throw .parsingAndValidationFailed(errors, validationResult)
    case (.invalid(let errors), true):
      // Custom parsers can reject values accepted by the JSON schema.
      throw .parsingFailed(errors)
    }
  }
}

/// A caller-owned compiled definition for repeated typed parsing.
///
/// Unlike an implicit global cache, this value has the lifetime chosen by its
/// caller. It retains its component and isolated preparation context. The
/// component's definition must remain stable while the compiled value is used.
/// Value-type components naturally satisfy this when copied into the value;
/// reference-type components must not mutate their definition after compilation.
public struct CompiledComponent<Component: JSONSchemaComponent> {
  private let component: Component
  private let definition: Schema
  private let context: Context

  fileprivate init(
    component: Component,
    validationContext: Context
  ) throws(SchemaIssue) {
    let context = validationContext.independentContext()
    self.component = component
    self.context = context
    self.definition = try Schema(rawSchema: component.schemaValue.value, context: context)
  }

  /// Performs a fresh evaluation and typed parse using the prepared definition.
  /// Errors retain the same parsing and validation distinction as the component.
  public func parseAndValidate(_ value: JSONValue) throws(ParseAndValidateIssue) -> Component.Output
  {
    try component.finishParsing(value, evaluation: definition.evaluate(value), context: context)
  }

  /// Parses lossless JSON text before validating against the prepared definition.
  public func parseAndValidate(instance: String) throws(ParseAndValidateIssue) -> Component.Output {
    let value: JSONValue
    do {
      value = try JSONValue.parse(instance)
    } catch {
      throw .decodingFailed(error)
    }
    return try parseAndValidate(value)
  }
}

// A component that captures non-Sendable state cannot be shared merely because
// its definition was compiled. Let the compiler check the component itself.
extension CompiledComponent: Sendable where Component: Sendable {}

extension JSONSchemaComponent {
  /// Prepares this component once, rather than building a fresh definition on
  /// every parse. Invalid schema construction is reported at this boundary.
  public func compile(
    validationContext: Context = .init(dialect: .draft2020_12)
  ) throws(SchemaIssue) -> CompiledComponent<Self> {
    try CompiledComponent(component: self, validationContext: validationContext)
  }
}

public indirect enum ParseAndValidateIssue: Error {
  case decodingFailed(Error)
  case parsingFailed([ParseIssue])
  case validationFailed(ValidationResult)
  case parsingAndValidationFailed([ParseIssue], ValidationResult)
}
