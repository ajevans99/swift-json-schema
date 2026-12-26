import JSONSchema

/// A component that represents a JSON property.
/// Used in the ``JSONObject/init(with:)`` initializer to define the properties of an object schema.
public protocol JSONPropertyComponent {
  associatedtype Value: JSONSchemaComponent
  associatedtype Output

  var key: String { get }
  var isRequired: Bool { get }
  var value: Value { get }

  func parse(_ input: [JSONKey: JSONValue]) -> Parsed<Output, ParseIssue>

  /// Does the same as ``parse(_:)`` for a part of a document, but leaves issues in the parser.
  ///
  /// This is how the library calls components. Others only have to implement ``parse(_:)``.
  @_documentation(visibility: internal)
  func output(
    from input: inout PropertyInput,
    with parser: inout ComponentParser
  ) throws(ComponentFailure) -> Output
}
