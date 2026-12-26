import JSONSchema

public protocol JSONComposableComponent: JSONSchemaComponent {}

public protocol JSONComposableCollectionComponent: JSONComposableComponent {
  associatedtype Output

  var components: [any JSONSchemaComponent<Output>] { get }

  init(
    into output: Output.Type,
    @JSONSchemaCollectionBuilder<Output> _ builder: () -> [JSONComponents.AnySchemaComponent<
      Output
    >]
  )
}

extension JSONComposableCollectionComponent where Output == JSONValue {
  public init(
    @JSONSchemaCollectionBuilder<JSONValue> _ builder: () -> [JSONComponents.AnySchemaComponent<
      JSONValue
    >]
  ) { self.init(into: JSONValue.self, builder) }
}

public enum JSONComposition: Sendable {
  case anyOf
  case allOf
  case oneOf
  case not

  /// A component that accepts any of the given schemas.
  public struct AnyOf<Output>: JSONComposableCollectionComponent {
    public var schemaValue = SchemaValue.object([:])

    public let components: [any JSONSchemaComponent<Output>]

    public init(
      into output: Output.Type,
      @JSONSchemaCollectionBuilder<Output> _ builder: () -> [JSONComponents.AnySchemaComponent<
        Output
      >]
    ) {
      // Converting the whole array would cast every element while the program runs.
      components = builder().map { $0 }
      schemaValue[Keywords.AnyOf.name] = .array(components.map(\.schemaValue.value))
    }

    public func parse(_ value: JSONValue) -> Parsed<Output, ParseIssue> {
      ComponentParser.parse(value, with: self)
    }

    public func output(
      of value: JSONValue,
      with parser: inout ComponentParser
    ) throws(ComponentFailure) -> Output {
      guard parser.scope != nil else { return try parser.outputOfRoot(self, value: value) }
      var allIssues: [ParseIssue] = []
      for index in components.indices {
        let component = components[index]
        do throws(ComponentParser.BranchFailure) {
          return try parser.outputOfBranch(
            component,
            value: value,
            keyword: Keywords.AnyOf.name,
            index: index,
            composition: .anyOf
          )
        } catch {
          switch error {
          case .unavailable(let issue): throw parser.failure(issue)
          case .invalid(let issues): allIssues.append(contentsOf: issues)
          }
        }
      }
      throw parser.failure(
        .compositionFailure(type: .anyOf, reason: "did not match any", nestedErrors: allIssues)
      )
    }
  }

  /// A component that requires all of the schemas to be valid.
  public struct AllOf<Output>: JSONComposableCollectionComponent {
    public var schemaValue = SchemaValue.object([:])

    public let components: [any JSONSchemaComponent<Output>]

    public init(
      into output: Output.Type,
      @JSONSchemaCollectionBuilder<Output> _ builder: () -> [JSONComponents.AnySchemaComponent<
        Output
      >]
    ) {
      // Converting the whole array would cast every element while the program runs.
      components = builder().map { $0 }
      schemaValue[Keywords.AllOf.name] = .array(components.map(\.schemaValue.value))
    }

    public func parse(_ value: JSONValue) -> Parsed<Output, ParseIssue> {
      ComponentParser.parse(value, with: self)
    }

    public func output(
      of value: JSONValue,
      with parser: inout ComponentParser
    ) throws(ComponentFailure) -> Output {
      guard parser.scope != nil else { return try parser.outputOfRoot(self, value: value) }
      var allIssues: [ParseIssue] = []
      var firstOutput: Output?
      var hasFailure = false
      for index in components.indices {
        let component = components[index]
        do throws(ComponentParser.BranchFailure) {
          let output = try parser.outputOfBranch(
            component,
            value: value,
            keyword: Keywords.AllOf.name,
            index: index,
            composition: .allOf
          )
          if firstOutput == nil { firstOutput = output }
        } catch {
          switch error {
          case .unavailable(let issue): throw parser.failure(issue)
          case .invalid(let issues):
            hasFailure = true
            allIssues.append(contentsOf: issues)
          }
        }
      }
      guard let firstOutput, !hasFailure else {
        throw parser.failure(
          .compositionFailure(type: .allOf, reason: "did not match all", nestedErrors: allIssues)
        )
      }
      return firstOutput
    }
  }

  /// A component that requires exactly one of the schemas to be valid.
  public struct OneOf<Output>: JSONComposableCollectionComponent {
    public var schemaValue = SchemaValue.object([:])

    public let components: [any JSONSchemaComponent<Output>]

    public init(
      into output: Output.Type,
      @JSONSchemaCollectionBuilder<Output> _ builder: () -> [JSONComponents.AnySchemaComponent<
        Output
      >]
    ) {
      // Converting the whole array would cast every element while the program runs.
      components = builder().map { $0 }
      schemaValue[Keywords.OneOf.name] = .array(components.map(\.schemaValue.value))
    }

    public func parse(_ value: JSONValue) -> Parsed<Output, ParseIssue> {
      ComponentParser.parse(value, with: self)
    }

    public func output(
      of value: JSONValue,
      with parser: inout ComponentParser
    ) throws(ComponentFailure) -> Output {
      guard parser.scope != nil else { return try parser.outputOfRoot(self, value: value) }
      var allIssues: [ParseIssue] = []
      var firstOutput: Output?
      var matchCount = 0
      for index in components.indices {
        let component = components[index]
        do throws(ComponentParser.BranchFailure) {
          let output = try parser.outputOfBranch(
            component,
            value: value,
            keyword: Keywords.OneOf.name,
            index: index,
            composition: .oneOf
          )
          if matchCount == 0 { firstOutput = output }
          matchCount += 1
        } catch {
          switch error {
          case .unavailable(let issue): throw parser.failure(issue)
          case .invalid(let issues): allIssues.append(contentsOf: issues)
          }
        }
      }
      guard let firstOutput else {
        throw parser.failure(
          .compositionFailure(type: .oneOf, reason: "no match found", nestedErrors: allIssues)
        )
      }
      guard matchCount == 1 else {
        throw parser.failure(
          .compositionFailure(type: .oneOf, reason: "multiple matches found", nestedErrors: [])
        )
      }
      return firstOutput
    }
  }

  /// A component that requires the value to not match the given schema.
  public struct Not<Component: JSONSchemaComponent>: JSONComposableComponent {
    public var schemaValue = SchemaValue.object([:])

    public let component: Component

    public init(@JSONSchemaBuilder _ builder: () -> Component) {
      component = builder()
      schemaValue[Keywords.Not.name] = component.schemaValue.value
    }

    public func parse(_ value: JSONValue) -> Parsed<JSONValue, ParseIssue> {
      ComponentParser.parse(value, with: self)
    }

    public func output(
      of value: JSONValue,
      with parser: inout ComponentParser
    ) throws(ComponentFailure) -> JSONValue {
      guard parser.scope != nil else { return try parser.outputOfRoot(self, value: value) }
      do throws(ComponentParser.BranchFailure) {
        _ = try parser.outputOfBranch(
          component,
          value: value,
          keyword: Keywords.Not.name,
          composition: .not
        )
      } catch {
        switch error {
        case .unavailable(let issue): throw parser.failure(issue)
        case .invalid: return value
        }
      }
      throw parser.failure(
        .compositionFailure(type: .not, reason: "valid against not schema", nestedErrors: [])
      )
    }
  }
}
