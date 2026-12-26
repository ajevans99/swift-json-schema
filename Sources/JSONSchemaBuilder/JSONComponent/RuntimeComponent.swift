import JSONSchema

/// A component that wraps a runtime ``Schema`` instance.
/// Validation is performed using the provided schema and any valid input is
/// returned unchanged.
public struct RuntimeComponent: JSONSchemaComponent {
  public enum UnsupportedSchemaTypeError: Error {
    case unsupportedType(String)
  }
  public var schemaValue: SchemaValue
  let schema: Schema

  public init(rawSchema: JSONValue, dialect: Dialect = .draft2020_12) throws {
    switch rawSchema {
    case .boolean(let bool):
      self.schemaValue = .boolean(bool)
    case .object(let dict):
      self.schemaValue = .object(dict)
    default:
      throw UnsupportedSchemaTypeError.unsupportedType(
        "Unsupported rawSchema type encountered: \(rawSchema)"
      )
    }
    self.schema = try Schema(rawSchema: rawSchema, context: .init(dialect: dialect))
  }

  public func parse(_ value: JSONValue) -> Parsed<JSONValue, ParseIssue> {
    ComponentParser.parse(value, with: self)
  }

  @_documentation(visibility: internal)
  public func output(
    of value: JSONValue,
    with parser: inout ComponentParser
  ) throws(ComponentFailure) -> JSONValue {
    let result = schema.validate(value)
    guard result.isValid else { throw parser.failure(.runtimeValidationIssue(result)) }
    return value
  }
}
