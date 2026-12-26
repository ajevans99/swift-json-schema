import JSONSchema

/// A JSON array type component for use in ``JSONSchemaBuilder``.
public struct JSONArray<T: JSONSchemaComponent>: JSONSchemaComponent {
  public var schemaValue = SchemaValue.object([:])

  let items: T

  /// Creates a new JSON array schema component.
  /// - Parameter items: A JSON schema component for validating each item in the array.
  public init(@JSONSchemaBuilder items: () -> T) {
    let items = items()
    self.items = items
    schemaValue[Keywords.TypeKeyword.name] = .string(JSONType.array.rawValue)
    schemaValue[Keywords.Items.name] = items.schemaValue.value
  }

  /// Creates a new JSON array schema component.
  public init() where T == JSONAnyValue {
    items = JSONAnyValue()
    schemaValue[Keywords.TypeKeyword.name] = .string(JSONType.array.rawValue)
  }

  public func parse(_ value: JSONValue) -> Parsed<[T.Output], ParseIssue> {
    ComponentParser.parse(value, with: self)
  }

  @_documentation(visibility: internal)
  public func output(
    of value: JSONValue,
    with parser: inout ComponentParser
  ) throws(ComponentFailure) -> [T.Output] {
    guard parser.scope != nil else { return try parser.outputOfRoot(self, value: value) }
    guard case .array(let array) = value else {
      throw parser.failure(.typeMismatch(expected: .array, actual: value))
    }
    let issueCount = parser.issues.count
    let outputs = parser.outputs(of: array, from: items)
    guard parser.issues.count == issueCount else { throw ComponentFailure() }
    return outputs
  }
}

extension ComponentParser {
  /// Parses the items of an array and returns the outputs of the valid ones.
  fileprivate mutating func outputs<Item: JSONSchemaComponent>(
    of array: [JSONValue],
    from item: Item
  ) -> [Item.Output] {
    guard !array.isEmpty else { return Array() }
    // Appending the outputs would look up types for each of them. So would a closure that needs
    // to know the type of the component for the array.
    return [Item.Output](unsafeUninitializedCapacity: array.count) { outputs, count in
      for index in array.indices {
        do throws(ComponentFailure) {
          let output = try output(
            of: array[index],
            from: item,
            keyword: Keywords.Items.self,
            appliedTo: .index(index)
          )
          outputs.initializeElement(at: count, to: output)
          count += 1
        } catch {
          // The items after it may have issues too.
        }
      }
    }
  }
}

extension JSONArray {
  /// Each item is a schema that corresponds to each index of the document's array. That is, an array where the first element validates the first element of the input array, the second element validates the second element of the input array, etc.
  /// - Parameter prefixItems: A closure that returns an array of JSON schemas representing the prefix items.
  /// - Returns: A new `JSONArray` with the prefix items set.
  public func prefixItems(
    @JSONSchemaCollectionBuilder<JSONValue> _ prefixItems: () -> [JSONComponents.AnySchemaComponent<
      JSONValue
    >]
  ) -> Self {
    var copy = self
    copy.schemaValue[Keywords.PrefixItems.name] = .array(
      prefixItems().map { $0.schemaValue.value }
    )
    return copy
  }

  /// Schema options applied to any values not evaluated by an `items`, `prefixItems`, or `contains` keyword.
  /// - Parameter unevaluatedItems: A closure that returns a JSON schema representing the unevaluated items.
  /// - Returns: A new `JSONArray` with the unevaluated items set.
  public func unevaluatedItems<Component: JSONSchemaComponent>(
    @JSONSchemaBuilder _ unevaluatedItems: () -> Component
  ) -> Self {
    var copy = self
    copy.schemaValue[Keywords.UnevaluatedItems.name] = unevaluatedItems().schemaValue.value
    return copy
  }

  /// Adds a `contains` schema to the schema.
  /// - Parameter contains: A closure that returns a JSON schema representing the `contains` schema.
  /// - Returns: A new `JSONArray` with the `contains` schema set.
  public func contains(@JSONSchemaBuilder _ contains: () -> any JSONSchemaComponent) -> Self {
    var copy = self
    copy.schemaValue[Keywords.Contains.name] = contains().schemaValue.value
    return copy
  }

  /// Used with `contains` to minimum number of times a schema matches a `contains` constraint.
  /// - Parameter minContains: An integer representing the minimum number of `contains`.
  /// - Returns: A new `JSONArray` with the minimum number of `contains` set.
  public func minContains(_ minContains: Int) -> Self {
    var copy = self
    copy.schemaValue[Keywords.MinContains.name] = .integer(minContains)
    return copy
  }

  /// Used with `contains` to maximum number of times a schema matches a `contains` constraint.
  /// - Parameter maxContains: An integer representing the maximum number of `contains`.
  /// - Returns: A new `JSONArray` with the maximum number of `contains` set.
  public func maxContains(_ maxContains: Int) -> Self {
    var copy = self
    copy.schemaValue[Keywords.MaxContains.name] = .integer(maxContains)
    return copy
  }

  /// Adds a minimum number of items to the schema.
  /// - Parameter minItems: An integer representing the minimum number of items.
  /// - Returns: A new `JSONArray` with the minimum number of items set.
  public func minItems(_ minItems: Int) -> Self {
    var copy = self
    copy.schemaValue[Keywords.MinItems.name] = .integer(minItems)
    return copy
  }

  /// Adds a maximum number of items to the schema.
  /// - Parameter maxItems: An integer representing the maximum number of items.
  /// - Returns: A new `JSONArray` with the maximum number of items set.
  public func maxItems(_ maxItems: Int) -> Self {
    var copy = self
    copy.schemaValue[Keywords.MaxItems.name] = .integer(maxItems)
    return copy
  }

  /// Ensures that each item in the array is unique.
  /// - Returns: A new `JSONArray` with the unique items constraint set.
  public func uniqueItems(_ value: Bool = true) -> Self {
    var copy = self
    copy.schemaValue[Keywords.UniqueItems.name] = .boolean(value)
    return copy
  }
}
