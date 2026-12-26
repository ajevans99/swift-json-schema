import JSONSchema

extension JSONPropertyComponents {
  /// A component that conditionally applies one of two property collections.
  public enum Conditional<First: PropertyCollection, Second: PropertyCollection>: PropertyCollection
  where First.Output == Second.Output {
    public var schemaValue: SchemaValue {
      switch self {
      case .first(let first): first.schemaValue
      case .second(let second): second.schemaValue
      }
    }

    public var requiredKeys: [String] {
      switch self {
      case .first(let first): first.requiredKeys
      case .second(let second): second.requiredKeys
      }
    }

    case first(First)
    case second(Second)

    public func validate(_ input: [JSONKey: JSONValue]) -> Parsed<First.Output, ParseIssue> {
      ComponentParser.parse(input, with: self)
    }

    @_documentation(visibility: internal)
    public func output(
      from input: inout PropertyInput,
      with parser: inout ComponentParser
    ) throws(ComponentFailure) -> First.Output {
      switch self {
      case .first(let first): try first.output(from: &input, with: &parser)
      case .second(let second): try second.output(from: &input, with: &parser)
      }
    }
  }
}
