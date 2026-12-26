import JSONSchema

extension JSONSchemaComponent {
  /// Modifies valid components by applying a transform with additional validation.
  /// - Parameter transform: The transform to apply to the output.
  /// - Returns: A new component that applies the transform.
  public func flatMap<NewComponent: JSONSchemaComponent>(
    _ transform: @Sendable @escaping (Output) -> NewComponent
  ) -> JSONComponents.FlatMap<NewComponent, Self> { .init(upstream: self, transform: transform) }
}

extension JSONComponents {
  public struct FlatMap<NewSchemaComponent: JSONSchemaComponent, Upstream: JSONSchemaComponent>:
    JSONSchemaComponent
  {
    public var schemaValue: SchemaValue {
      get { upstream.schemaValue }
      set { upstream.schemaValue = newValue }
    }

    var upstream: Upstream
    let transform: @Sendable (Upstream.Output) -> NewSchemaComponent

    init(upstream: Upstream, transform: @Sendable @escaping (Upstream.Output) -> NewSchemaComponent)
    {
      self.upstream = upstream
      self.transform = transform
    }

    public func parse(_ value: JSONValue) -> Parsed<NewSchemaComponent.Output, ParseIssue> {
      ComponentParser.parse(value, with: self)
    }

    @_documentation(visibility: internal)
    public func output(
      of value: JSONValue,
      with parser: inout ComponentParser
    ) throws(ComponentFailure) -> NewSchemaComponent.Output {
      let output = try upstream.output(of: value, with: &parser)
      return try parser.call(transform, with: output).output(of: value, with: &parser)
    }
  }
}
