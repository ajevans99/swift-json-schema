import JSONSchema

/// A JSON object schema component for use in ``JSONSchemaBuilder``.
public struct JSONObject<Props: PropertyCollection>: JSONSchemaComponent {
  public var schemaValue = SchemaValue.object([:])

  let properties: Props

  /// Constructs a new `JSONObject` with the provided properties.
  ///
  /// Example:
  /// ```swift
  /// let schema = JSONObject {
  ///   JSONProperty(key: "name", value: JSONString())
  /// }
  /// ```
  /// - Parameter properties: A closure that returns an collection of `JSONProperty` instances.
  public init(@JSONPropertySchemaBuilder with properties: () -> Props) {
    self.properties = properties()

    var keywords = JSONValue.Object(minimumCapacity: 4)
    keywords[JSONKey(Keywords.TypeKeyword.name)] = .string(JSONType.object.rawValue)
    let requiredKeys = self.properties.requiredKeys
    if !requiredKeys.isEmpty {
      keywords[JSONKey(Keywords.Required.name)] = .array(requiredKeys.map { .string($0) })
    }
    if case .object(let properties) = self.properties.schemaValue, !properties.isEmpty {
      keywords[JSONKey(Keywords.Properties.name)] = .object(properties)
    }
    schemaValue = .object(keywords)
  }

  /// Creates a new `JSONObject` with no property requirements.
  public init() where Props == EmptyPropertyCollection { self.init(with: {}) }

  public func parse(_ input: JSONValue) -> Parsed<Props.Output, ParseIssue> {
    ComponentParser.parse(input, with: self)
  }

  @_documentation(visibility: internal)
  public func output(
    of value: JSONValue,
    with parser: inout ComponentParser
  ) throws(ComponentFailure) -> Props.Output {
    guard parser.scope != nil else { return try parser.outputOfRoot(self, value: value) }
    guard case .object(let members) = value else {
      throw parser.failure(.typeMismatch(expected: .object, actual: value))
    }
    var input = PropertyInput(members)
    return try properties.output(from: &input, with: &parser)
  }
}

extension JSONSchemaComponent {
  /// Adds a pattern properties schema to the object schema.
  /// - Parameter patternProperties: A closure that returns an array of JSON properties representing the pattern properties.
  /// - Returns: A new `JSONObject` with the pattern properties set.
  public func patternProperties<Pattern: PropertyCollection>(
    @JSONPropertySchemaBuilder _ patternProperties: () -> Pattern
  ) -> JSONComponents.PatternProperties<Self, Pattern> {
    JSONComponents.PatternProperties(
      base: self,
      patternPropertiesSchema: patternProperties()
    )
  }

  /// Parses additional properties alongside the base component's output.
  ///
  /// The output is `(Output, AdditionalPropertiesParseResult<C.Output>)`. For an empty
  /// ``JSONObject/init()``, the base output is `Void`; map the additional matches to
  /// obtain a dictionary:
  /// ```swift
  /// let schema = JSONObject()
  ///   .additionalProperties {
  ///     JSONString()
  ///   }
  ///   .map(\.1.matches)
  /// let values: [String: String] = try schema.parseAndValidate(["name": "Ada"])
  /// ```
  ///
  /// - Parameter additionalProperties: A closure that returns a JSON schema representing the additional properties.
  /// - Returns: A component whose output includes successfully parsed additional properties.
  public func additionalProperties<C: JSONSchemaComponent>(
    @JSONSchemaBuilder _ additionalProperties: () -> C
  ) -> JSONComponents.AdditionalProperties<Self, C> {
    JSONComponents.AdditionalProperties(
      base: self,
      additionalProperties: additionalProperties()
    )
  }

  /// Adds a constant additional properties flag to the schema.
  /// - Parameter flag: A boolean value that will be used for the
  ///   ``Keywords.AdditionalProperties`` keyword.
  /// - Returns: A copy of the receiver with the keyword set.
  public func additionalProperties(_ flag: Bool) -> Self {
    var copy = self
    copy.schemaValue[Keywords.AdditionalProperties.name] = .boolean(flag)
    return copy
  }

  /// Adds a constant additional properties flag using a ``JSONBooleanSchema``.
  /// - Parameter flag: The boolean schema used for the keyword.
  /// - Returns: A copy of the receiver with the keyword set.
  public func additionalProperties(_ flag: JSONBooleanSchema) -> Self {
    var copy = self
    copy.schemaValue[Keywords.AdditionalProperties.name] = flag.schemaValue.value
    return copy
  }

  /// Adds unevaluated properties to the schema.
  /// - Parameter content: A closure that returns a JSON schema representing the unevaluated properties.
  /// - Returns: A new `JSONObject` with the unevaluated properties set.
  public func unevaluatedProperties<C: JSONSchemaComponent>(
    @JSONSchemaBuilder _ content: () -> C
  ) -> Self {
    var copy = self
    copy.schemaValue[Keywords.UnevaluatedProperties.name] = content().schemaValue.value
    return copy
  }

  /// Adds a minimum number of properties constraint to the schema.
  /// - Parameter value: The minimum number of properties that the object must have.
  /// - Returns: A new `JSONObject` with the min properties constraint set.
  public func minProperties(_ value: Int) -> Self {
    var copy = self
    copy.schemaValue[Keywords.MinProperties.name] = .integer(value)
    return copy
  }

  /// Adds a maximum number of properties constraint to the schema.
  /// - Parameter value: The maximum number of properties that the object must have.
  /// - Returns: A new `JSONObject` with the max properties constraint set.
  public func maxProperties(_ value: Int) -> Self {
    var copy = self
    copy.schemaValue[Keywords.MaxProperties.name] = .integer(value)
    return copy
  }
}
