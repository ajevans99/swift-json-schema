import JSONSchema

@resultBuilder public struct JSONPropertySchemaBuilder {
  public static func buildBlock() -> EmptyPropertyCollection { .init() }

  public static func buildBlock<Component: PropertyCollection>(_ component: Component) -> Component
  { component }

  @available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
  public static func buildBlock<Component: JSONPropertyComponent>(
    _ component: Component
  ) -> PropertyTuple<Component> { .init(component) }

  @available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
  public static func buildBlock<each Component: JSONPropertyComponent>(
    _ component: repeat each Component
  ) -> PropertyTuple<repeat each Component> { .init(repeat each component) }

  public static func buildOptional<Component: PropertyCollection>(
    _ component: Component?
  ) -> JSONPropertyComponents.OptionalComponent<Component> { .init(wrapped: component) }

  public static func buildEither<TrueComponent, FalseComponent>(
    first component: TrueComponent
  ) -> JSONPropertyComponents.Conditional<TrueComponent, FalseComponent> { .first(component) }

  public static func buildEither<TrueComponent, FalseComponent>(
    second component: FalseComponent
  ) -> JSONPropertyComponents.Conditional<TrueComponent, FalseComponent> { .second(component) }

  public static func buildArray<Component: PropertyCollection>(
    _ components: [Component]
  ) -> JSONPropertyComponents.PropertyArray<Component> {
    .init(components: components)
  }
}

public protocol PropertyCollection {
  associatedtype Output

  var schemaValue: SchemaValue { get }
  var requiredKeys: [String] { get }
  func validate(_ dictionary: [JSONKey: JSONValue]) -> Parsed<Output, ParseIssue>

  /// Does the same as ``validate(_:)`` for a part of a document, but leaves issues in the parser.
  ///
  /// This is how the library calls collections. Others only have to implement ``validate(_:)``.
  @_documentation(visibility: internal)
  func output(
    from input: inout PropertyInput,
    with parser: inout ComponentParser
  ) throws(ComponentFailure) -> Output
}

public struct EmptyPropertyCollection: PropertyCollection {
  public let schemaValue: SchemaValue = .object([:])
  public let requiredKeys: [String] = []

  public func validate(_ dictionary: [JSONKey: JSONValue]) -> Parsed<Void, ParseIssue> {
    .valid(())
  }

  @_documentation(visibility: internal)
  public func output(
    from input: inout PropertyInput,
    with parser: inout ComponentParser
  ) throws(ComponentFailure) {}
}

@available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
public struct PropertyTuple<each Property: JSONPropertyComponent>: PropertyCollection {
  /// The properties, each in a ``PropertyBox`` for its type.
  ///
  /// Using an element of a stored tuple copies the whole tuple with all of the components inside
  /// it, which would happen for each value. This way, copying a schema is cheap too.
  private let boxes: [AnyPropertyBox]

  init(_ property: repeat each Property) {
    var count = 0
    func countProperty<Prop>(_: Prop.Type) { count += 1 }
    repeat countProperty((each Property).self)

    var boxes: [AnyPropertyBox] = []
    boxes.reserveCapacity(count)
    func addBox<Prop>(for property: Prop) { boxes.append(PropertyBox(property)) }
    repeat addBox(for: each property)
    self.boxes = boxes
  }

  /// The box of the property at a position, which must have the given type.
  private func box<Prop>(at index: Int, for _: Prop.Type) -> PropertyBox<Prop> {
    unsafeDowncast(boxes[index], to: PropertyBox<Prop>.self)
  }

  public var schemaValue: SchemaValue {
    var output = JSONValue.Object(minimumCapacity: boxes.count)
    var index = 0
    // The natural `for x in repeat each property { … }` form crashes
    // SwiftPM tests at runtime under Swift 6.1.x (codegen bug, fixed in
    // 6.3); use the helper-function pack-expansion form instead.
    func addSchema<Prop: JSONPropertyComponent>(of type: Prop.Type) {
      let box = box(at: index, for: type)
      index += 1
      output[JSONKey(box.property.key)] = box.property.value.schemaValue.value
    }
    repeat addSchema(of: (each Property).self)
    return .object(output)
  }

  public var requiredKeys: [String] {
    var keys = [String]()
    var index = 0
    // See note in `schemaValue` re: Swift 6.1.x pack-iteration codegen bug.
    func addKeyIfRequired<Prop: JSONPropertyComponent>(of type: Prop.Type) {
      let box = box(at: index, for: type)
      index += 1
      if box.property.isRequired { keys.append(box.property.key) }
    }
    repeat addKeyIfRequired(of: (each Property).self)
    return keys
  }

  public func validate(
    _ dictionary: [JSONKey: JSONValue]
  ) -> Parsed<(repeat (each Property).Output), ParseIssue> {
    ComponentParser.parse(dictionary, with: self)
  }

  @_documentation(visibility: internal)
  public func output(
    from input: inout PropertyInput,
    with parser: inout ComponentParser
  ) throws(ComponentFailure) -> (repeat (each Property).Output) {
    var index = 0
    func output<Prop: JSONPropertyComponent>(
      of type: Prop.Type
    ) throws(ComponentFailure) -> Prop.Output {
      let box = box(at: index, for: type)
      index += 1
      return try box.property.output(from: &input, with: &parser)
    }

    do throws(ComponentFailure) {
      return (repeat try output(of: (each Property).self))
    } catch {
      // The properties after the first invalid one may have issues too.
      let parsedCount = index
      index = 0
      func findIssues<Prop: JSONPropertyComponent>(with type: Prop.Type) {
        if index >= parsedCount {
          _ = try? box(at: index, for: type).property.output(from: &input, with: &parser)
        }
        index += 1
      }
      repeat findIssues(with: (each Property).self)
      throw error
    }
  }
}

private class AnyPropertyBox {}

private final class PropertyBox<Property>: AnyPropertyBox {
  let property: Property

  init(_ property: Property) { self.property = property }
}
