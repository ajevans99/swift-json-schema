import JSONSchema

/// A JSON null schema component for use in ``JSONSchemaBuilder``.
public struct JSONNull: JSONSchemaComponent {
  public var schemaValue: SchemaValue = .object([
    JSONKey(Keywords.TypeKeyword.name): .string(JSONType.null.rawValue)
  ])

  public init() {}

  public func parse(_ value: JSONValue) -> Parsed<Void, ParseIssue> {
    ComponentParser.parse(value, with: self)
  }

  @_documentation(visibility: internal)
  public func output(
    of value: JSONValue,
    with parser: inout ComponentParser
  ) throws(ComponentFailure) {
    if case .null = value { return }
    throw parser.failure(.typeMismatch(expected: .null, actual: value))
  }
}
