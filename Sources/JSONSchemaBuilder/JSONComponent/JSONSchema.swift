import JSONSchema

/// Analogous to `Group` in SwiftUI, this component can be used to group other components together.
/// It can also be used to transform the output of the grouped components.
public struct JSONSchema<Components: JSONSchemaComponent, NewOutput>: JSONSchemaComponent {
  public var schemaValue: SchemaValue {
    get { components.schemaValue }
    set { components.schemaValue = newValue }
  }

  let transform: (Components.Output) -> NewOutput

  var components: Components

  /// Creates a new schema component and transforms the validated result into a new type.
  /// - Parameters:
  ///   - transform: The transform to apply to the output.
  ///   - component: The components to group together.
  public init(
    _ transform: @escaping (Components.Output) -> NewOutput,
    @JSONSchemaBuilder component: () -> Components
  ) {
    self.transform = transform
    self.components = component()
    // Capture the canonical recursive parser before callers add root-only transformations.
    SchemaDocumentScope.current?.retainRecursive(self)
  }

  public func parse(_ value: JSONValue) -> Parsed<NewOutput, ParseIssue> {
    ComponentParser.parse(value, with: self)
  }

  @_documentation(visibility: internal)
  public func output(
    of value: JSONValue,
    with parser: inout ComponentParser
  ) throws(ComponentFailure) -> NewOutput {
    let output = try components.output(of: value, with: &parser)
    return parser.call(transform, with: output)
  }
}

extension JSONSchema where NewOutput == JSONValue, Components == JSONComponents.MergedComponent {
  /// Creates a new schema component.
  /// - Parameter components: The components to group together.
  public init(
    @JSONSchemaCollectionBuilder<JSONValue> components: () -> [JSONComponents.AnySchemaComponent<
      JSONValue
    >]
  ) {
    self.transform = { $0 }
    self.components = JSONComponents.MergedComponent(components: components())
  }
}
