import JSONSchema

/// Parses a document with components, which pass it on to the components inside them.
///
/// This is an implementation detail that is only public because the protocols of components refer
/// to it. Generic code has to look up the type of every `Parsed` value while the program runs,
/// which takes longer than parsing most values and makes threads wait for each other. So
/// components return their outputs as they are, and leave issues here.
@_documentation(visibility: internal)
public struct ComponentParser {
  /// Where in the document the parser is, or `nil` until the root component has set that up.
  var scope: ParsingScope?
  /// Everything that was wrong so far.
  var issues: [ParseIssue] = []
  /// The schemas of types that references have led to, by type. Recursive types would otherwise
  /// build theirs for each value.
  private var schemas: [ObjectIdentifier: AnySharedSchema] = [:]

  /// Creates a parser that continues where a component outside of the library was called.
  init() { scope = ParsingScope.current }

  init(scope: ParsingScope) { self.scope = scope }

  /// Records what is wrong with a value. The component has to throw the result.
  mutating func failure(_ issue: ParseIssue) -> ComponentFailure {
    issues.append(issue)
    return ComponentFailure()
  }

  /// Drops the issues with something that doesn't have to be valid.
  mutating func removeIssues(since count: Int) {
    issues.removeLast(issues.count - count)
  }
}

/// Says that a component couldn't parse a value. The issues are in the parser.
@_documentation(visibility: internal)
public struct ComponentFailure: Error {}

/// The members of an object that properties are parsed from.
@_documentation(visibility: internal)
public struct PropertyInput {
  private let members: JSONValue.Object
  /// The position after the last member that was asked for.
  private var nextPosition = 0
  /// The members in the form that components outside of the library need.
  private(set) lazy var dictionary: [JSONKey: JSONValue] = {
    var dictionary = [JSONKey: JSONValue](minimumCapacity: members.count)
    for (name, value) in members { dictionary[name] = value }
    return dictionary
  }()

  init(_ members: JSONValue.Object) { self.members = members }

  init(_ dictionary: [JSONKey: JSONValue]) {
    self.members = JSONValue.Object(uniqueKeysWithValues: dictionary.lazy.map { ($0, $1) })
    self.dictionary = dictionary
  }

  /// The value of a member.
  mutating func value(named name: JSONKey) -> JSONValue? {
    // Objects usually have their members in the order that the properties were declared in.
    if nextPosition < members.count, members.keys[nextPosition] == name {
      nextPosition += 1
      return members.values[nextPosition - 1]
    }
    guard let position = members.index(forKey: name) else { return nil }
    nextPosition = position + 1
    return members.values[position]
  }
}

// MARK: - Components outside of the library

extension ComponentParser {
  /// Calls a closure from outside of the library. If it parses something itself, that is a part of
  /// what is being parsed here, as it is for other components.
  @inline(__always)
  func call<Input, Output>(_ transform: (Input) -> Output, with input: Input) -> Output {
    guard let scope else { return transform(input) }
    return ParsingScope.$current.withValue(scope) { transform(input) }
  }
}

extension JSONSchemaComponent {
  @_documentation(visibility: internal)
  public func output(
    of value: JSONValue,
    with parser: inout ComponentParser
  ) throws(ComponentFailure) -> Output {
    try parser.output(of: ParsingScope.$current.withValue(parser.scope) { parse(value) })
  }
}

extension JSONPropertyComponent {
  @_documentation(visibility: internal)
  public func output(
    from input: inout PropertyInput,
    with parser: inout ComponentParser
  ) throws(ComponentFailure) -> Output {
    let dictionary = input.dictionary
    return try parser.output(
      of: ParsingScope.$current.withValue(parser.scope) { parse(dictionary) }
    )
  }
}

extension PropertyCollection {
  @_documentation(visibility: internal)
  public func output(
    from input: inout PropertyInput,
    with parser: inout ComponentParser
  ) throws(ComponentFailure) -> Output {
    let dictionary = input.dictionary
    return try parser.output(
      of: ParsingScope.$current.withValue(parser.scope) { validate(dictionary) }
    )
  }
}

extension ComponentParser {
  fileprivate mutating func output<Output>(
    of parsed: Parsed<Output, ParseIssue>
  ) throws(ComponentFailure) -> Output {
    switch parsed {
    case .valid(let output): return output
    case .invalid(let issues):
      self.issues.append(contentsOf: issues)
      throw ComponentFailure()
    }
  }

  static func parse<Component: JSONSchemaComponent>(
    _ value: JSONValue,
    with component: Component
  ) -> Parsed<Component.Output, ParseIssue> {
    var parser = ComponentParser()
    do throws(ComponentFailure) {
      return .valid(try component.output(of: value, with: &parser))
    } catch {
      return .invalid(parser.issues)
    }
  }

  static func parse<Property: JSONPropertyComponent>(
    _ dictionary: [JSONKey: JSONValue],
    with property: Property
  ) -> Parsed<Property.Output, ParseIssue> {
    var parser = ComponentParser()
    var input = PropertyInput(dictionary)
    do throws(ComponentFailure) {
      return .valid(try property.output(from: &input, with: &parser))
    } catch {
      return .invalid(parser.issues)
    }
  }

  static func parse<Properties: PropertyCollection>(
    _ dictionary: [JSONKey: JSONValue],
    with properties: Properties
  ) -> Parsed<Properties.Output, ParseIssue> {
    var parser = ComponentParser()
    var input = PropertyInput(dictionary)
    do throws(ComponentFailure) {
      return .valid(try properties.output(from: &input, with: &parser))
    } catch {
      return .invalid(parser.issues)
    }
  }
}

// MARK: - Parts of a document

extension ComponentParser {
  /// Parses a document. Its root is the first component that depends on the scope.
  mutating func outputOfRoot<Component: JSONSchemaComponent>(
    _ component: Component,
    value: JSONValue
  ) throws(ComponentFailure) -> Component.Output {
    scope = ParsingScope(definition: component.schemaValue.value, instance: value)
    defer { scope = nil }
    return try component.output(of: value, with: &self)
  }

  /// Parses the instance or a part of it with a component whose schema is in the value of a
  /// keyword.
  mutating func output<Component: JSONSchemaComponent>(
    of value: JSONValue,
    from component: Component,
    keyword: any Keyword.Type,
    at member: JSONPointer.Component? = nil,
    appliedTo part: JSONPointer.Component? = nil
  ) throws(ComponentFailure) -> Component.Output {
    guard !Self.isIndependentOfScope(Component.self),
      let mark = scope?.enter(keyword: keyword, at: member, appliedTo: part, instance: value)
    else { return try component.output(of: value, with: &self) }
    defer { scope?.leave(to: mark) }
    return try component.output(of: value, with: &self)
  }

  /// Whether components of a type never ask for the scope, as most values in a document.
  private static func isIndependentOfScope(_ component: Any.Type) -> Bool {
    component == JSONString.self || component == JSONInteger.self || component == JSONNumber.self
      || component == JSONBoolean.self || component == JSONNull.self
  }
}

// MARK: - Compositions

extension ComponentParser {
  /// Why there is no output from a branch.
  enum BranchFailure: Error {
    /// The branch can't be evaluated, so the composition can't be either.
    case unavailable(ParseIssue)
    /// The schema of the branch doesn't allow the instance.
    case rejected(SchemaEvaluation)
    case invalid([ParseIssue])

    /// The issues with the branch. Describing them takes longer than parsing most values, so that
    /// should only happen if they are reported.
    var issues: [ParseIssue] {
      switch self {
      case .unavailable(let issue): [issue]
      case .rejected(let evaluation): [.runtimeValidationIssue(evaluation.result)]
      case .invalid(let issues): issues
      }
    }
  }

  /// Parses the instance with a branch of a composition if its schema allows that.
  mutating func outputOfBranch<Component: JSONSchemaComponent>(
    _ component: Component,
    value: JSONValue,
    keyword: any Keyword.Type,
    index: Int? = nil,
    composition: JSONComposition
  ) throws(BranchFailure) -> Component.Output {
    let evaluation: SchemaEvaluation
    do throws(ParseIssue) {
      evaluation = try branchEvaluation(
        component,
        value: value,
        keyword: keyword,
        index: index,
        composition: composition
      )
    } catch {
      throw .unavailable(error)
    }
    guard evaluation.isValid else { throw .rejected(evaluation) }

    let issueCount = issues.count
    let mark = scope?.enterBranch(evaluation, instance: value)
    defer { if let mark { scope?.leave(to: mark) } }
    do throws(ComponentFailure) {
      return try component.output(of: value, with: &self)
    } catch {
      let branchIssues = Array(issues[issueCount...])
      removeIssues(since: issueCount)
      throw .invalid(branchIssues)
    }
  }

  private mutating func branchEvaluation<Component: JSONSchemaComponent>(
    _ component: Component,
    value: JSONValue,
    keyword: any Keyword.Type,
    index: Int?,
    composition: JSONComposition
  ) throws(ParseIssue) -> SchemaEvaluation {
    // Retained components still contain the references rewritten during document finalization.
    let schema = component.schemaValue
    let matchingSchema: JSONValue
    do {
      matchingSchema =
        try SchemaDocumentScope.current?.resolvedSchema(schema.value) ?? schema.value
    } catch {
      throw .compositionFailure(
        type: composition,
        reason: "document schema resolution failed: \(error)",
        nestedErrors: []
      )
    }
    if let evaluation = scope?
      .branchEvaluation(of: matchingSchema, keyword: keyword, index: index, instance: value)
    {
      return evaluation
    }
    // Type-erased projections and flatMap can parse a different schema shape.
    // Only context-independent schemas may be evaluated outside their recorded scope.
    if scope?.allowsIndependentEvaluation == true, let context = scope?.context,
      !ParsingScope.hasCustomVocabulary(schema.value),
      !ParsingScope.containsReference(schema.value)
    {
      return component.definition(context: context.independentContext()).evaluate(value)
    }
    throw .compositionFailure(
      type: composition,
      reason:
        "branch validation is unavailable in the enclosing schema; referenced or custom-vocabulary projections require matching schema structure",
      nestedErrors: []
    )
  }
}

// MARK: - References

extension ComponentParser {
  /// Parses the instance with the component that a reference leads to.
  mutating func outputOfTarget<Component: JSONSchemaComponent>(
    _ component: Component,
    value: JSONValue,
    keyword: any Keyword.Type,
    referenceSchema: SchemaValue,
    documentContext: SchemaDocumentContext? = nil
  ) throws(ComponentFailure) -> Component.Output {
    guard scope != nil else { return try component.output(of: value, with: &self) }
    let matchingSchema: JSONValue
    do {
      matchingSchema =
        try SchemaDocumentScope.current?.resolvedSchema(referenceSchema.value)
        ?? referenceSchema.value
    } catch {
      throw failure(
        .compositionFailure(
          type: .allOf,
          reason: "document schema resolution failed: \(error)",
          nestedErrors: []
        )
      )
    }
    let target: SchemaEvaluation?
    if let source = scope?.evaluation(of: matchingSchema)
      ?? documentContext.flatMap({ evaluation(of: referenceSchema, in: $0) })
    {
      if let uri = referenceSchema[keyword.name]?.string,
        SchemaDocumentScope.current?.isInlined(uri) == true
      {
        // An inlined reference is evaluated directly at its use site.
        return try component.output(of: value, with: &self)
      }
      target = source.target(of: keyword, instance: value)
    } else {
      target = nil
    }
    // An unmatched reference cannot lend a detached context to nested compositions.
    let mark = scope?.enterTarget(target, instance: value)
    defer { if let mark { scope?.leave(to: mark) } }
    return try component.output(of: value, with: &self)
  }

  /// The evaluation of the schema that the parser is in, if that is a reference in a document.
  private mutating func evaluation(
    of referenceSchema: SchemaValue,
    in documentContext: SchemaDocumentContext
  ) -> SchemaEvaluation? {
    guard let source = scope?.evaluation, let rootSchema = scope?.rootSchema,
      documentContext.matchesReference(
        source: source.schema,
        referenceSchema: referenceSchema,
        rootSchema: rootSchema
      )
    else { return nil }
    return source
  }

  /// The schema of a type that a reference leads to.
  @available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
  mutating func schema<T: Schemable>(of type: T.Type) -> T.Schema {
    // Casting an existential would take longer than parsing many values.
    if let known = schemas[ObjectIdentifier(type)] {
      return unsafeDowncast(known, to: SharedSchema<T.Schema>.self).schema
    }
    let schema = T.schema
    schemas[ObjectIdentifier(type)] = SharedSchema(schema)
    return schema
  }
}

private class AnySharedSchema {}

private final class SharedSchema<Schema>: AnySharedSchema {
  let schema: Schema

  init(_ schema: Schema) { self.schema = schema }
}
