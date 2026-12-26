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
    let name = JSONKey(key)
    guard let jsonValue = input[name] else { return .valid(nil) }
    // Mapping the output would look up more types while the program runs.
    switch parse(jsonValue, named: name) {
    case .valid(let output): return .valid(output)
    case .invalid(let errors): return .invalid(errors)
    }
  }

  func parse(
    _ input: [JSONKey: JSONValue],
    default missingOutput: Value.Output
  ) -> Parsed<Value.Output, ParseIssue> {
    let name = JSONKey(key)
    guard let jsonValue = input[name] else { return .valid(missingOutput) }
    return parse(jsonValue, named: name)
  }

  func parseRequired(_ input: [JSONKey: JSONValue]) -> Parsed<Value.Output, ParseIssue> {
    let name = JSONKey(key)
    guard let jsonValue = input[name] else { return Self.missing(key) }
    return parse(jsonValue, named: name)
  }

  // Inlining this would look up its types even if nothing is missing.
  @inline(never)
  private static func missing(_ key: String) -> Parsed<Value.Output, ParseIssue> {
    .error(.missingRequiredProperty(property: key))
  }

  @inline(__always)
  private func parse(_ input: JSONValue, named name: JSONKey) -> Parsed<Value.Output, ParseIssue> {
    let location = ParsingScope.propertyLocation
    return ParsingScope.parse(
      value,
      value: input,
      keyword: location?.keyword ?? Keywords.Properties.name,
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

/// A property that can be parsed without wrapping the output of its value into an optional.
protocol DirectPropertyComponent: JSONPropertyComponent {
  /// Parses the property if it is there.
  func parseRequired(_ input: [JSONKey: JSONValue]) -> Parsed<Value.Output, ParseIssue>

  /// Parses the property, which has a default output if it isn't there.
  func parse(
    _ input: [JSONKey: JSONValue],
    default missingOutput: Value.Output
  ) -> Parsed<Value.Output, ParseIssue>
}
