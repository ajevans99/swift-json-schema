import JSONSchema

/// A typed wrapper around the ``$dynamicRef`` keyword that plugs directly into the
/// ``JSONSchemaBuilder`` APIs.
///
/// Use this component when you have declared a matching ``JSONSchemaComponent/dynamicAnchor(_:)``
/// elsewhere in the same schema (for example via the ``@Schemable`` macro) and you want to reuse
/// that object definition without re-encoding it. The component preserves strong typing by
/// delegating validation back through ``Schemable/schema`` for `T`.
@available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
public struct JSONDynamicReference<T: Schemable>: JSONSchemaComponent {
  public typealias Output = T

  public var schemaValue: SchemaValue
  private let anchor: String

  /// Creates a dynamic reference to the specified anchor name.
  ///
  /// - Parameter anchor: The fragment identifier (sans leading `#`) that points to a
  ///   ``JSONSchemaComponent/dynamicAnchor(_:)`` declaration.
  public init(anchor: String) {
    self.anchor = anchor
    self.schemaValue = .object([JSONKey(Keywords.DynamicReference.name): .string("#\(anchor)")])
  }

  /// Creates a dynamic reference that automatically resolves its anchor name from the
  /// referenced type using `String(reflecting:)`.
  public init() {
    self.init(anchor: T.defaultAnchor)
  }

  /// Parses the incoming value using `T`'s schema so the caller continues to work with strongly
  /// typed Swift values.
  public func parse(_ value: JSONValue) -> Parsed<T, ParseIssue> {
    if let context = SchemaDocumentScope.current {
      guard let schema = context.recursiveComponent(for: ObjectIdentifier(T.self)) else {
        // A cached inline schema was built outside the document's construction scope.
        return SchemaDocumentScope.$current.withValue(nil) { parse(T.schema, value: value) }
      }
      return parse(schema, value: value)
    }
    return parse(ParsingScope.current?.schema(of: T.self) ?? T.schema, value: value)
  }

  private func parse<C: JSONSchemaComponent>(_ schema: C, value: JSONValue) -> Parsed<T, ParseIssue>
  {
    ParsingScope.parseReference(
      schema,
      value: value,
      keyword: Keywords.DynamicReference.name,
      referenceSchema: schemaValue
    )
    .flatMap { output in
      guard let typedOutput = output as? T else {
        return .invalid([.compactMapValueNil(value: value)])
      }
      return .valid(typedOutput)
    }
  }
}
