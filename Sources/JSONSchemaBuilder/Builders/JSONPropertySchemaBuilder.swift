import JSONSchema

@resultBuilder public struct JSONPropertySchemaBuilder {
  public static func buildBlock() -> EmptyPropertyCollection { .init() }

  public static func buildBlock<Component: PropertyCollection>(_ component: Component) -> Component
  { component }

  @available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
  public static func buildBlock<Component: JSONPropertyComponent>(
    _ component: Component
  ) -> PropertyTuple<Component> { .init(property: component) }

  @available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
  public static func buildBlock<each Component: JSONPropertyComponent>(
    _ component: repeat each Component
  ) -> PropertyTuple<repeat each Component> { .init(property: (repeat each component)) }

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
}

public struct EmptyPropertyCollection: PropertyCollection {
  public let schemaValue: SchemaValue = .object([:])
  public let requiredKeys: [String] = []

  public func validate(_ dictionary: [JSONKey: JSONValue]) -> Parsed<Void, ParseIssue> {
    .valid(())
  }
}

@available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
public struct PropertyTuple<each Property: JSONPropertyComponent>: PropertyCollection {
  let property: (repeat each Property)

  public var schemaValue: SchemaValue {
    var output = SchemaValue.object([:])
    // The natural `for x in repeat each property { … }` form crashes
    // SwiftPM tests at runtime under Swift 6.1.x (codegen bug, fixed in
    // 6.3); use the helper-function pack-expansion form instead.
    func schemaForProperty<Prop: JSONPropertyComponent>(_ property: Prop) {
      output[property.key] = property.value.schemaValue.value
    }
    repeat schemaForProperty(each property)
    return output
  }

  public var requiredKeys: [String] {
    var keys = [String]()
    // See note in `schemaValue` re: Swift 6.1.x pack-iteration codegen bug.
    func addKeyIfRequired<Prop: JSONPropertyComponent>(_ property: Prop) {
      if property.isRequired { keys.append(property.key) }
    }
    repeat addKeyIfRequired(each property)
    return keys
  }

  public func validate(
    _ dictionary: [JSONKey: JSONValue]
  ) -> Parsed<(repeat (each Property).Output), ParseIssue> {
    // This is the same as zipping all the results, but it looks up fewer types while the program
    // runs, and it doesn't copy the outputs.
    var errors: [ParseIssue] = []
    var parsedCount = 0
    func parse<Prop: JSONPropertyComponent>(_ property: Prop) throws -> Prop.Output {
      parsedCount += 1
      switch property.parse(dictionary) {
      case .valid(let output): return output
      case .invalid(let issues):
        errors = issues
        throw Invalid()
      }
    }

    do {
      let outputs = (repeat try parse(each property))
      return .valid(outputs)
    } catch {
      // The properties after the first invalid one may have errors too.
      func collectErrors<Prop: JSONPropertyComponent>(_ property: Prop) {
        guard parsedCount == 0 else {
          parsedCount -= 1
          return
        }
        if case .invalid(let issues) = property.parse(dictionary) {
          errors.append(contentsOf: issues)
        }
      }
      repeat collectErrors(each property)
      return .invalid(errors)
    }
  }
}
