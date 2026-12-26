import JSONSchema

extension JSONComponents {
  /// A component that makes the output of the upstream component optional.
  /// When the wrapped component is nil, the output of validation is `.valid(nil)` and the schema accepts any input.
  public struct OptionalComponent<Wrapped: JSONSchemaComponent>: JSONSchemaComponent {
    public var schemaValue: SchemaValue {
      get { wrapped?.schemaValue ?? .object([:]) }
      set { wrapped?.schemaValue = newValue }
    }

    var wrapped: Wrapped?

    public init(wrapped: Wrapped?) { self.wrapped = wrapped }

    public func parse(_ value: JSONValue) -> Parsed<Wrapped.Output?, ParseIssue> {
      ComponentParser.parse(value, with: self)
    }

    @_documentation(visibility: internal)
    public func output(
      of value: JSONValue,
      with parser: inout ComponentParser
    ) throws(ComponentFailure) -> Wrapped.Output? {
      guard let wrapped else { return nil }
      return try wrapped.output(of: value, with: &parser)
    }
  }
}
