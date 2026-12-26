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

    let documentURL = baseURI.withoutFragment ?? baseURI
    context.registerDocument(rawSchema, at: documentURL)

    let context = context.borrowing()
    switch rawSchema {
    case .boolean(let boolValue):
      self.schema = BooleanSchema(
        schemaValue: boolValue,
        location: location,
        context: context,
        documentURL: documentURL
      )
    case .object(let schemaDict):
      self.schema = try ObjectSchema(
        schemaValue: schemaDict,
        location: location,
        context: context,
        baseURI: baseURI,
        documentURL: documentURL
      )
    default:
      throw .schemaShouldBeBooleanOrObject
    }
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
  var location: JSONPointer { get }
  var context: Context { get }
  var documentURL: URL { get }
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
  /// Whether both were compiled from the same place, which can happen more than once.
  func isSameSchema(as other: any EvaluableSchema) -> Bool {
    self === other
      || location == other.location && documentURL == other.documentURL
        && context.sharesStorage(with: other.context)
  }
}

package final class BooleanSchema: EvaluableSchema {
  let schemaValue: Bool
  let location: JSONPointer
  let context: Context
  let documentURL: URL
  private let cache = SchemaCache()

  package init(
    schemaValue: Bool,
    location: JSONPointer,
    context: Context,
    documentURL: URL = URL(string: "https://swift-json-schema.invalid/in-memory")!
  ) {
    self.schemaValue = schemaValue
    self.location = location
    self.context = context
    self.documentURL = documentURL
  }

  var rawSchema: JSONValue { .boolean(schemaValue) }

  var absoluteLocation: URL? {
    cache.selfLocation { location.absoluteLocation(relativeTo: documentURL) }
  }

  var appliesInPlace: Bool { false }

  func evaluate(_ instance: JSONValue, in evaluation: inout Evaluation) -> Evaluation.Outcome {
    schemaValue ? .valid : evaluation.fail(self, .keywordFailure(keyword: "boolean", errors: []))
  }

  func makeError(
    _ failure: EvaluationLog.Failure,
    at instanceLocation: JSONPointer,
    causes: [ValidationError]
  ) -> ValidationError {
    ValidationError(
      keyword: "boolean",
      message: "",
      keywordLocation: location,
      absoluteKeywordLocation: absoluteLocation,
      instanceLocation: instanceLocation
    )
  }

  package func asSchema() -> Schema {
    .init(schema: self, context: context)
  }
}

package final class ObjectSchema: EvaluableSchema {
  let schemaValue: JSONValue.Object
  let location: JSONPointer
  let context: Context
  let keywords: [any Keyword]
  /// The keywords that evaluation involves, in the order it needs them.
  private let evaluatedKeywords: ContiguousArray<any EvaluatedKeyword>
  /// Keywords without a definition, which are annotations with their own value, sorted by name.
  private let unknownKeywords: ContiguousArray<UnknownKeyword>
  let appliesInPlace: Bool
  private let allowsNoMatches: Bool
  let uri: URL
  let documentURL: URL
  private let cache: SchemaCache

  package init(
    schemaValue: JSONValue.Object,
    location: JSONPointer,
    context: Context,
    baseURI: URL = URL(string: "https://swift-json-schema.invalid/in-memory")!,
    documentURL: URL = URL(string: "https://swift-json-schema.invalid/in-memory")!
  ) throws(SchemaIssue) {
    self.schemaValue = schemaValue
    self.location = location
    self.context = context
    self.documentURL = documentURL
    let (uri, keywords, cache) = try Self.collectKeywords(
      from: schemaValue,
      location: location,
      context: context,
      baseURI: baseURI
    )
    self.uri = uri
    self.keywords = keywords
    self.cache = cache

    self.evaluatedKeywords = ContiguousArray(
      keywords.lazy.compactMap(\.evaluated)
        .filter {
          // A `contentSchema` describes nothing without a media type.
          !($0 is Keywords.ContentSchema) || schemaValue[Keywords.ContentMediaType.name] != nil
        }
    )
    self.appliesInPlace = keywords.contains { type(of: $0).appliesInPlace }
    self.allowsNoMatches = keywords.contains {
      $0 is Keywords.MinContains && $0.value.exactInteger == 0
    }
    let knownKeywords = Set(keywords.map { type(of: $0).name })
    self.unknownKeywords = ContiguousArray(
      schemaValue.keys.filter { !knownKeywords.contains($0.rawValue) }.sorted()
        .map { name in
          UnknownKeyword(
            name: name.rawValue,
            value: schemaValue[name]!,
            context: KeywordContext(
              location: location.appending(.key(name)),
              context: context,
              uri: uri,
              locations: cache
            )
          )
        }
    )
  }

  private static func collectKeywords(
    from schemaValue: JSONValue.Object,
    location: JSONPointer,
    context: Context,
    baseURI: URL
  ) throws(SchemaIssue) -> (uri: URL, keywords: [any Keyword], cache: SchemaCache) {
    var keywords = [any Keyword]()
    var processedURI = baseURI

    var didProcessIdentiferKeyword = false
    // Keywords created under the same base URI share memoized absolute locations.
    var locations = SchemaCache()

    var activeVocabularies = context.activeVocabularies

    // First pass: Process $schema to inherit metaschema vocabularies
    if let schemaKeywordValue = schemaValue[Keywords.SchemaKeyword.name] {
      let keywordLocation = location.appending(.key(Keywords.SchemaKeyword.name))
      let schemaKeyword = Keywords.SchemaKeyword(
        value: schemaKeywordValue,
        context: .init(
          location: keywordLocation,
          context: context,
          uri: processedURI,
          locations: locations
        )
      )
      keywords.append(schemaKeyword)

      if let vocabularies = schemaKeyword.resolvedVocabularies() {
        activeVocabularies = vocabularies
      }
    }

    // Next, process vocabulary keyword to determine active vocabularies declared on schema
    if let vocabularyValue = schemaValue[Keywords.Vocabulary.name] {
      let keywordLocation = location.appending(.key(Keywords.Vocabulary.name))
      let vocabulary = Keywords.Vocabulary(
        value: vocabularyValue,
        context: .init(
          location: keywordLocation,
          context: context,
          uri: processedURI,
          locations: locations
        )
      )
      keywords.append(vocabulary)

      // Validate vocabularies
      try vocabulary.validateVocabularies()

      // Set active vocabularies in the context for sub-schemas
      activeVocabularies = vocabulary.getActiveVocabularies()
    }

    // Get keywords filtered by active vocabularies (either from $vocabulary or context)
    let availableKeywords = context.dialect.keywords(activeVocabularies: activeVocabularies)

    return context.withActiveVocabularies(activeVocabularies) {
      // Second pass: Process all other keywords using filtered keyword list
      for keywordType in availableKeywords where schemaValue[keywordType.name] != nil {
        // Skip vocabulary keyword as it's already processed
        if keywordType.name == Keywords.Vocabulary.name
          || keywordType.name == Keywords.SchemaKeyword.name
        {
          continue
        }

        let value = schemaValue[keywordType.name]!
        let keywordLocation = location.appending(.key(keywordType.name))
        let keyword = keywordType.init(
          value: value,
          context: .init(
            location: keywordLocation,
            context: context,
            uri: processedURI,
            locations: locations
          )
        )
        keywords.append(keyword)

        if let identifier = keyword as? (any IdentifierKeyword) {
          identifier.processIdentifier()

          if let id = identifier as? Keywords.Identifier {
            processedURI = id.processSubschema(baseURI: baseURI)
            didProcessIdentiferKeyword = true
            locations = SchemaCache()
          }
        }
      }

      if location.isRoot && !didProcessIdentiferKeyword {
        let documentURL = baseURI.withoutFragment ?? baseURI
        context.registerIdentifier(
          baseURI,
          location: .init(document: documentURL, pointer: location)
        )
      }

      return (processedURI, keywords, locations)
    }
  }

  var rawSchema: JSONValue { .object(schemaValue) }

  var absoluteLocation: URL? {
    cache.selfLocation { location.absoluteLocation(relativeTo: uri) }
  }

  /// The dynamic anchors of the resource that this schema belongs to, which are in scope while
  /// it is evaluated.
  ///
  /// The resource is identified by the schema's base URI, not by its document: a document can
  /// contain several resources, and anchors of the others are not in scope. The URI never keeps
  /// its fragment, because anchors are registered for resource URLs without one.
  func resourceAnchors(version: Int) -> ResourceAnchors? {
    cache.resourceAnchors(version: version) {
      context.dynamicAnchors(of: uri.withoutFragment ?? documentURL)
    }
  }

  func evaluate(_ instance: JSONValue, in evaluation: inout Evaluation) -> Evaluation.Outcome {
    let scopeCount = evaluation.dynamicScope.count
    evaluation.dynamicScope.enterResource(of: self)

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

    evaluation.dynamicScope.leave(to: scopeCount)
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
