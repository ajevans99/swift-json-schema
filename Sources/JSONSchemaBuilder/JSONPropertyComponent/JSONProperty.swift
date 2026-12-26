import JSONSchema

/// A JSON property component for use in ``JSONPropertySchemaBuilder``.
///
/// This component is used to represent a key-value pair in a JSON object.
/// The key is a `String` and the value is a ``JSONSchemaComponent``.
/// Empty strings are valid property names and are emitted like any other key.
public struct JSONProperty<Value: JSONSchemaComponent>: DirectPropertyComponent {
  public let key: String
  public let isRequired = false
  public let value: Value

  /// Creates a new JSON property component with a key and a value.
  /// The value is created with a builder closure and is used the validate the key-value pair.
  /// - Parameters:
  ///   - key: The key for the property.
  ///   - builder: The builder closure to create the schema component for the value.
  public init(key: String, @JSONSchemaBuilder builder: () -> Value) {
    self.key = key
    self.value = builder()
  }

  /// Creates a new JSON property component with a key and a value.
  /// The schema component for validating the key-value pair.
  /// - Parameters:
  ///   - key: The key for the property.
  ///   - value: The schema component for validating the value.
  public init(key: String, value: Value) {
    self.key = key
    self.value = value
  }

  /// Creates a new JSON property component with a key. It accepts any value type.
  public init(key: String) where Value == JSONAnyValue {
    self.key = key
    self.value = JSONAnyValue()
  }

  public func parse(_ input: [JSONKey: JSONValue]) -> Parsed<Value.Output?, ParseIssue> {
    ComponentParser.parse(input, with: self)
  }

  @_documentation(visibility: internal)
  public func output(
    from input: inout PropertyInput,
    with parser: inout ComponentParser
  ) throws(ComponentFailure) -> Value.Output? {
    let name = JSONKey(key)
    guard let member = input.value(named: name) else { return nil }
    return try output(of: member, named: name, with: &parser)
  }

  func requiredOutput(
    from input: inout PropertyInput,
    with parser: inout ComponentParser
  ) throws(ComponentFailure) -> Value.Output {
    let name = JSONKey(key)
    guard let member = input.value(named: name) else {
      throw parser.failure(.missingRequiredProperty(property: key))
    }
    return try output(of: member, named: name, with: &parser)
  }

  func output(
    from input: inout PropertyInput,
    with parser: inout ComponentParser,
    orWhenMissing missingOutput: () -> Value.Output
  ) throws(ComponentFailure) -> Value.Output {
    let name = JSONKey(key)
    guard let member = input.value(named: name) else { return missingOutput() }
    return try output(of: member, named: name, with: &parser)
  }

  @inline(__always)
  private func output(
    of member: JSONValue,
    named name: JSONKey,
    with parser: inout ComponentParser
  ) throws(ComponentFailure) -> Value.Output {
    let location = parser.scope?.propertyLocation
    return try parser.output(
      of: member,
      from: value,
      keyword: location?.keyword ?? Keywords.Properties.self,
      at: .key(name),
      appliedTo: .key(location?.instanceKey ?? name)
    )
  }

  /// By default, a property is not required and will validate as `.valid(nil)` if the key is not present in the input value.
  /// This method will mark the property as required and will validate as `.error` if the key is not present in the input value.
  public func required() -> JSONPropertyComponents.CompactMap<Self, Value.Output> {
    // CompactMap type will also wrap property as `isRequired = true`
    .init(upstream: self, parser: .required)
  }
}

/// A property whose value can be parsed without wrapping its output into an optional.
protocol DirectPropertyComponent: JSONPropertyComponent {
  /// The output of the value. It is a failure if the property isn't there.
  func requiredOutput(
    from input: inout PropertyInput,
    with parser: inout ComponentParser
  ) throws(ComponentFailure) -> Value.Output

  /// The output of the value, or another one if the property isn't there.
  func output(
    from input: inout PropertyInput,
    with parser: inout ComponentParser,
    orWhenMissing missingOutput: () -> Value.Output
  ) throws(ComponentFailure) -> Value.Output
}
