import Foundation

public struct Schema: ValidatableSchema {
  let schema: any EvaluableSchema
  /// Keeps the storage that the compiled schema borrows alive, unless this schema is cached in it.
  let context: Context

  var rawSchema: JSONValue { schema.rawSchema }
  var location: JSONPointer { schema.location }
  var documentURL: URL { schema.documentURL }

  public init(
    rawSchema: JSONValue,
    location: JSONPointer = .init(),
    context: Context,
    baseURI: URL = URL(string: "https://swift-json-schema.invalid/in-memory")!
  ) throws(SchemaIssue) {
    self.context = context

    let resource = SchemaResource(uri: baseURI)
    let document = context.registerDocument(rawSchema, at: resource.url)
    self.schema = try Self.compile(
      rawSchema,
      at: .root(location),
      in: resource,
      context: context.borrowing()
    )
    // References find the parts of the document here instead of compiling them again.
    if location.isRoot { document?.setCompiledSchema(schema) }
  }

  public init(
    instance: String,
    dialect: Dialect = .draft2020_12,
    remoteSchemas: [String: JSONValue] = [:],
    formatValidators: [any FormatValidator] = []
  ) throws {
    try self.init(
      rawSchema: JSONValue.parse(instance),
      context: .init(
        dialect: dialect,
        remoteSchema: remoteSchemas,
        formatValidators: formatValidators
      )
    )
  }

  @available(*, deprecated, message: "Omit decoder: to preserve JSON number precision.")
  public init(
    instance: String,
    dialect: Dialect = .draft2020_12,
    decoder: JSONDecoder,
    remoteSchemas: [String: JSONValue] = [:],
    formatValidators: [any FormatValidator] = []
  ) throws {
    let value = try decoder.decode(JSONValue.self, from: Data(instance.utf8))
    try self.init(
      rawSchema: value,
      context: .init(
        dialect: dialect,
        remoteSchema: remoteSchemas,
        formatValidators: formatValidators
      )
    )
  }

  init(schema: any EvaluableSchema, context: Context) {
    self.schema = schema
    self.context = context
  }

  /// Compiles a schema and everything inside it.
  static func compile(
    _ rawSchema: JSONValue,
    at position: SchemaPosition,
    in resource: SchemaResource,
    context: Context,
    vocabularies: Set<String>? = nil,
    isFreeOfIdentifiers: Bool = false
  ) throws(SchemaIssue) -> any EvaluableSchema {
    switch rawSchema {
    case .boolean(let value):
      BooleanSchema(value, at: position, in: resource, context: context)
    case .object(let schemaValue):
      try ObjectSchema(
        schemaValue,
        at: position,
        in: resource,
        context: context,
        vocabularies: vocabularies,
        isFreeOfIdentifiers: isFreeOfIdentifiers
      )
    default:
      throw .schemaShouldBeBooleanOrObject
    }
  }

  func cached(in owner: Context) -> Schema {
    guard context.sharesStorage(with: owner) else { return self }
    return Schema(schema: schema, context: context.borrowing())
  }

  func retainingContext() -> Schema {
    Schema(schema: schema, context: context.retaining())
  }

  /// Each call is an independent evaluation, including calls made reentrantly by a custom format
  /// validator.
  public func validate(_ instance: JSONValue, at location: JSONPointer) -> ValidationResult {
    var evaluation = Evaluation()
    let outcome = withExtendedLifetime(context) {
      schema.evaluate(instance, in: &evaluation)
    }
    return ValidationResult(
      EvaluationReport(
        schema: self,
        instance: instance,
        rootLocation: location,
        instanceLocation: location,
        log: evaluation.log
      ),
      outcome: outcome
    )
  }

  /// Validates this schema against its dialect's meta-schema.
  ///
  /// This method loads the meta-schema for the dialect used by this schema
  /// and validates the schema's raw JSON representation against it.
  ///
  /// - Returns: A `ValidationResult` indicating whether the schema is valid
  ///   according to its meta-schema.
  /// - Throws: An error if the meta-schema cannot be loaded.
  ///
  /// Example:
  /// ```swift
  /// let schema = try Schema(instance: """
  ///   {
  ///     "type": "object",
  ///     "properties": {
  ///       "name": { "type": "string" }
  ///     }
  ///   }
  ///   """)
  /// let result = try schema.validateAgainstMetaSchema()
  /// print(result.isValid) // true
  /// ```
  public func validateAgainstMetaSchema() throws -> ValidationResult {
    let metaSchema = try context.dialect.loadMetaSchema()
    return metaSchema.validate(rawSchema)
  }
}

/// A compiled schema that can take part in an evaluation.
protocol EvaluableSchema: FailureSource {
  var context: Context { get }
  var position: SchemaPosition { get }
  /// The resource around the schema, which its own `$id` is relative to.
  var base: SchemaResource { get }
  var rawSchema: JSONValue { get }
  var jsonValue: JSONValue { get }
  /// The location of the schema in terms of its resource's URI.
  var absoluteLocation: URL? { get }
  /// Whether a keyword applies another schema to the same instance, as every step of a
  /// reference loop must.
  var appliesInPlace: Bool { get }

  func evaluate(_ instance: JSONValue, in evaluation: inout Evaluation) -> Evaluation.Outcome
}

extension EvaluableSchema {
  var location: JSONPointer { position.pointer }
  var documentURL: URL { base.url }

  /// Whether both were compiled from the same place, which can happen more than once.
  func isSameSchema(as other: any EvaluableSchema) -> Bool {
    self === other
      || position.isSame(as: other.position) && base.url == other.base.url
        && context.sharesStorage(with: other.context)
  }
}

package final class BooleanSchema: EvaluableSchema {
  let schemaValue: Bool
  let context: Context
  let position: SchemaPosition
  let base: SchemaResource

  // Only accessed through `base.synchronized`.
  nonisolated(unsafe) private var knownLocation: KeywordContext.Location?

  init(_ value: Bool, at position: SchemaPosition, in base: SchemaResource, context: Context) {
    self.schemaValue = value
    self.context = context
    self.position = position
    self.base = base
  }

  package convenience init(
    schemaValue: Bool,
    location: JSONPointer,
    context: Context,
    documentURL: URL = URL(string: "https://swift-json-schema.invalid/in-memory")!
  ) {
    self.init(
      schemaValue,
      at: .root(location),
      in: SchemaResource(uri: documentURL),
      context: context
    )
  }

  var rawSchema: JSONValue { .boolean(schemaValue) }
  var absoluteLocation: URL? { errorLocation.url }
  var appliesInPlace: Bool { false }

  private var errorLocation: KeywordContext.Location {
    if let known = base.synchronized({ knownLocation }) { return known }

    let pointer = position.pointer
    let location = KeywordContext.Location(pointer: pointer, url: base.location(of: pointer))
    base.synchronized { knownLocation = location }
    return location
  }

  func evaluate(_ instance: JSONValue, in evaluation: inout Evaluation) -> Evaluation.Outcome {
    schemaValue ? .valid : evaluation.fail(self, .keywordFailure(keyword: "boolean", errors: []))
  }

  func makeError(
    _ failure: EvaluationLog.Failure,
    at instanceLocation: JSONPointer,
    causes: [ValidationError]
  ) -> ValidationError {
    let location = errorLocation
    return ValidationError(
      keyword: "boolean",
      message: "",
      keywordLocation: location.pointer,
      absoluteKeywordLocation: location.url,
      instanceLocation: instanceLocation
    )
  }

  package func asSchema() -> Schema {
    .init(schema: self, context: context)
  }
}

package final class ObjectSchema: EvaluableSchema {
  let schemaValue: JSONValue.Object
  let base: SchemaResource
  /// The resource that the schema belongs to, which it may be the root of.
  let resource: SchemaResource
  let keywords: [any Keyword]
  let appliesInPlace: Bool

  private let keywordContext: KeywordContext
  /// The keywords that evaluation involves, in the order it needs them.
  private let evaluatedKeywords: ContiguousArray<any EvaluatedKeyword>
  /// Keywords without a definition, which are annotations with their own value, sorted by name.
  private let unknownKeywords: ContiguousArray<UnknownKeyword>
  private let allowsNoMatches: Bool
  /// Whether the schemas around this one limited its keywords.
  private let inheritsVocabularies: Bool

  // Only accessed through `resource.synchronized`.
  nonisolated(unsafe) private var knownLocation: URL??

  var context: Context { keywordContext.context }
  var position: SchemaPosition { keywordContext.position }
  var uri: URL { resource.uri }

  init(
    _ schemaValue: JSONValue.Object,
    at position: SchemaPosition,
    in base: SchemaResource,
    context: Context,
    vocabularies inheritedVocabularies: Set<String>?,
    isFreeOfIdentifiers: Bool
  ) throws(SchemaIssue) {
    self.schemaValue = schemaValue
    self.base = base
    self.inheritsVocabularies = inheritedVocabularies != nil

    // Find out which keywords there are, so that they can be compiled in the order of the table.
    let table = context.dialect.keywordTable
    var known = KeywordOrders()
    for name in schemaValue.keys {
      if let order = table.order(of: name) { known.insert(order) }
    }
    func value(_ order: Int) -> JSONValue? {
      known.contains(order) ? schemaValue[table.names[order]] : nil
    }

    var vocabularies = inheritedVocabularies
    if let value = value(table.schema),
      let declared = Keywords.SchemaKeyword.vocabularies(of: value, in: context)
    {
      vocabularies = declared
    }
    if let value = value(table.vocabulary) {
      vocabularies = try Keywords.Vocabulary.vocabularies(in: value, dialect: context.dialect)
    }
    if let vocabularies, !vocabularies.isEmpty {
      known.subtract(table.inactiveKeywords(vocabularies: vocabularies))
    }

    var resource = base
    if let id = value(table.identifier)?.string,
      let uri = URL(string: id, relativeTo: base.uri)?.absoluteURL
    {
      context.registerIdentifier(
        uri,
        location: .init(document: base.url, pointer: position.pointer)
      )
      resource = SchemaResource(uri: uri)
    }

    let keywordContext = KeywordContext(
      context: context,
      position: position,
      resource: resource,
      vocabularies: vocabularies,
      isFreeOfIdentifiers: isFreeOfIdentifiers
    )
    var keywords: [any Keyword] = []
    keywords.reserveCapacity(known.count)
    var evaluatedKeywords: ContiguousArray<any EvaluatedKeyword> = []
    evaluatedKeywords.reserveCapacity(known.count)
    var appliesInPlace = false
    for order in known {
      let type = table.types[order]
      let keyword = type.init(value: schemaValue[table.names[order]]!, context: keywordContext)
      keyword.register()
      keywords.append(keyword)
      if let evaluated = keyword.evaluated { evaluatedKeywords.append(evaluated) }
      if type.appliesInPlace { appliesInPlace = true }
    }

    if case .root(let pointer) = position, pointer.isRoot, !known.contains(table.identifier) {
      context.registerIdentifier(base.uri, location: .init(document: base.url, pointer: pointer))
    }

    self.resource = resource
    self.keywordContext = keywordContext
    self.keywords = keywords
    self.evaluatedKeywords = evaluatedKeywords
    self.appliesInPlace = appliesInPlace
    self.allowsNoMatches = value(table.minContains)?.exactInteger == 0

    guard known.count < schemaValue.count else {
      self.unknownKeywords = []
      return
    }
    self.unknownKeywords = ContiguousArray(
      schemaValue.keys.filter { table.order(of: $0).map(known.contains) != true }.sorted()
        .map { UnknownKeyword(name: $0.rawValue, value: schemaValue[$0]!, context: keywordContext) }
    )
  }

  var rawSchema: JSONValue { .object(schemaValue) }

  var absoluteLocation: URL? {
    if let known = resource.synchronized({ knownLocation }) { return known }

    let location = resource.location(of: position.pointer)
    resource.synchronized { knownLocation = .some(location) }
    return location
  }

  /// The schema that a pointer leads to from this one, if compiling it separately would yield
  /// the same.
  func compiledSchema(at path: ArraySlice<JSONPointer.Component>) -> (any EvaluableSchema)? {
    guard let name = path.first?.key.rawValue else { return inheritsVocabularies ? nil : self }
    // References aren't subject to the vocabularies of the schemas around their target.
    guard keywordContext.vocabularies == nil,
      let keyword = keywords.first(where: { type(of: $0).name == name })
        as? any SubschemaContainer
    else { return nil }

    let rest = path.dropFirst()
    if let schema = keyword.subschema(at: nil) { return schema.compiledSchema(at: rest) }
    guard let member = rest.first,
      // On the way to a target, any `$id` counts as an identifier, even if it is only the name
      // of a member. Leave that to the reference resolver.
      keyword.value.object?[Keywords.Identifier.name]?.string == nil
    else { return nil }
    return keyword.subschema(at: member)?.compiledSchema(at: rest.dropFirst())
  }

  func evaluate(_ instance: JSONValue, in evaluation: inout Evaluation) -> Evaluation.Outcome {
    let scope = evaluation.dynamicScope.enter(self)

    var siblings = SiblingResults(
      firstAnnotation: evaluation.annotationCount,
      allowsNoMatches: allowsNoMatches
    )
    var outcome = Evaluation.Outcome.valid
    for keyword in evaluatedKeywords {
      let result = keyword.evaluate(instance, beside: &siblings, in: &evaluation)
      if result != .valid {
        outcome = result
        if result == .incomplete { break }
      }
    }
    for keyword in unknownKeywords {
      evaluation.annotate(keyword)
    }

    evaluation.dynamicScope.leave(to: scope)
    return outcome
  }

  func makeError(
    _ failure: EvaluationLog.Failure,
    at instanceLocation: JSONPointer,
    causes: [ValidationError]
  ) -> ValidationError {
    preconditionFailure("Object schemas only fail through their keywords")
  }

  package func asSchema() -> Schema {
    .init(schema: self, context: context)
  }
}

extension EvaluableSchema {
  func compiledSchema(
    at path: ArraySlice<JSONPointer.Component>
  ) -> (any EvaluableSchema)? {
    if let schema = self as? ObjectSchema { return schema.compiledSchema(at: path) }
    return path.isEmpty ? self : nil
  }
}
