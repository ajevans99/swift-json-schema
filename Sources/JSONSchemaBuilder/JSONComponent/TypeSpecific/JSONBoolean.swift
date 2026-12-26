import JSONSchema

/// A JSON boolean schema component for use in ``JSONSchemaBuilder``.
public struct JSONBoolean: JSONSchemaComponent {
  public var schemaValue: SchemaValue = .object([
    JSONKey(Keywords.TypeKeyword.name): .string(JSONType.boolean.rawValue)
  ])

  public init() {}

  public func parse(_ value: JSONValue) -> Parsed<Bool, ParseIssue> {
    ComponentParser.parse(value, with: self)
  }

  @_documentation(visibility: internal)
  public func output(
    of value: JSONValue,
    with parser: inout ComponentParser
  ) throws(ComponentFailure) -> Bool {
    if case .boolean(let bool) = value { return bool }
    throw parser.failure(.typeMismatch(expected: .boolean, actual: value))
  }
}
