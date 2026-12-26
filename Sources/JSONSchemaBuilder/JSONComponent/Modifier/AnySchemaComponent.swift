import JSONSchema

extension JSONSchemaComponent {
  public func eraseToAnySchemaComponent() -> JSONComponents.AnySchemaComponent<Self.Output> {
    .init(self)
  }
}

extension JSONComponents {
  /// Component for type erasure.
  public struct AnySchemaComponent<Output>: JSONSchemaComponent {
    private let parseValue: (JSONValue, inout ComponentParser) throws(ComponentFailure) -> Output
    public var schemaValue: SchemaValue

    public init<Component: JSONSchemaComponent>(_ component: Component)
    where Component.Output == Output {
      self.schemaValue = component.schemaValue
      self.parseValue = { (value, parser) throws(ComponentFailure) in
        try component.output(of: value, with: &parser)
      }
    }

    public func parse(_ value: JSONValue) -> Parsed<Output, ParseIssue> {
      ComponentParser.parse(value, with: self)
    }

    @_documentation(visibility: internal)
    public func output(
      of value: JSONValue,
      with parser: inout ComponentParser
    ) throws(ComponentFailure) -> Output {
      try parseValue(value, &parser)
    }
  }
}
