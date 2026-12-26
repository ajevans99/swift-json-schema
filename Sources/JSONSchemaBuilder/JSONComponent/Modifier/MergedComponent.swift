import JSONSchema

extension JSONSchemaComponent {
  public func merging<C: JSONSchemaComponent>(with other: C) -> JSONComponents.MergedComponent
  where Self.Output == JSONValue, C.Output == JSONValue {
    JSONComponents.MergedComponent(components: [
      JSONComponents.AnySchemaComponent(self),
      JSONComponents.AnySchemaComponent(other),
    ])
  }
}

extension JSONComponents {
  public struct MergedComponent: JSONSchemaComponent {
    public var schemaValue: SchemaValue {
      get {
        var result = SchemaValue.object([:])
        for component in components {
          result.merge(component.schemaValue)
        }
        result.merge(setSchemaValue)
        return result
      }
      set {
        setSchemaValue = newValue
      }
    }

    let components: [JSONComponents.AnySchemaComponent<JSONValue>]
    private var setSchemaValue: SchemaValue

    public init(components: [JSONComponents.AnySchemaComponent<JSONValue>]) {
      self.components = components
      self.setSchemaValue = .object([:])
    }

    public func parse(_ value: JSONValue) -> Parsed<JSONValue, ParseIssue> {
      ComponentParser.parse(value, with: self)
    }

    @_documentation(visibility: internal)
    public func output(
      of value: JSONValue,
      with parser: inout ComponentParser
    ) throws(ComponentFailure) -> JSONValue {
      let issueCount = parser.issues.count
      for component in components { _ = try? component.output(of: value, with: &parser) }
      guard parser.issues.count == issueCount else { throw ComponentFailure() }
      return value
    }
  }
}
