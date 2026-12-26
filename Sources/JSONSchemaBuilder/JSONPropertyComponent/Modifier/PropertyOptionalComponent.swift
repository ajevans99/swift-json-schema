import JSONSchema

extension JSONPropertyComponents {
  /// A property collection that wraps another property collection and makes it's validation result optional.
  public struct OptionalComponent<Wrapped: PropertyCollection>: PropertyCollection {
    public var schemaValue: SchemaValue { wrapped?.schemaValue ?? .object([:]) }

    public var requiredKeys: [String] { wrapped?.requiredKeys ?? [] }

    var wrapped: Wrapped?

    public init(wrapped: Wrapped?) { self.wrapped = wrapped }

    public func validate(_ input: [JSONKey: JSONValue]) -> Parsed<Wrapped.Output?, ParseIssue> {
      ComponentParser.parse(input, with: self)
    }

    @_documentation(visibility: internal)
    public func output(
      from input: inout PropertyInput,
      with parser: inout ComponentParser
    ) throws(ComponentFailure) -> Wrapped.Output? {
      guard let wrapped else { return nil }
      return try wrapped.output(from: &input, with: &parser)
    }
  }
}
