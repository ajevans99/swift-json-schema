import JSONSchema

extension JSONComponents {
  /// A component that conditionally applies one of two components based on the input value.
  public enum Conditional<First: JSONSchemaComponent, Second: JSONSchemaComponent>:
    JSONSchemaComponent
  where First.Output == Second.Output {
    public var schemaValue: SchemaValue {
      get {
        switch self {
        case .first(let first): first.schemaValue
        case .second(let second): second.schemaValue
        }
      }
      set {
        switch self {
        case .first(var first): first.schemaValue = newValue
        case .second(var second): second.schemaValue = newValue
        }
      }
    }

    case first(First)
    case second(Second)

    public func parse(_ value: JSONValue) -> Parsed<First.Output, ParseIssue> {
      ComponentParser.parse(value, with: self)
    }

    @_documentation(visibility: internal)
    public func output(
      of value: JSONValue,
      with parser: inout ComponentParser
    ) throws(ComponentFailure) -> First.Output {
      switch self {
      case .first(let first): try first.output(of: value, with: &parser)
      case .second(let second): try second.output(of: value, with: &parser)
      }
    }
  }
}
