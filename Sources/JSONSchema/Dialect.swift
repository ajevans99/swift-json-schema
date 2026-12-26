import Foundation

// swift-format-ignore: AlwaysUseLowerCamelCase
public enum Dialect: String, Hashable, Sendable {
  case draft2020_12 = "https://json-schema.org/draft/2020-12/schema"
  //  case draft2019_09
  //  case draft7
  //  case draft6
  //  case draft5

  init?(uri: String) {
    self.init(rawValue: uri)
  }

  /// The vocabularies supported by this dialect.
  package var supportedVocabularies: Set<String> {
    switch self {
    case .draft2020_12: Self.draft202012Vocabularies
    }
  }

  private static let draft202012Vocabularies: Set<String> = [
    "https://json-schema.org/draft/2020-12/vocab/core",
    "https://json-schema.org/draft/2020-12/vocab/applicator",
    "https://json-schema.org/draft/2020-12/vocab/unevaluated",
    "https://json-schema.org/draft/2020-12/vocab/validation",
    "https://json-schema.org/draft/2020-12/vocab/meta-data",
    "https://json-schema.org/draft/2020-12/vocab/format-annotation",
    "https://json-schema.org/draft/2020-12/vocab/content",
  ]

  /// The supported keywords by dialect.
  /// Order matters as some keywords require annoation results of others.
  /// In the future, keywords should define their own dependencies and order should be determined by a dependency graph algorithm.
  var keywordTable: KeywordTable {
    switch self {
    case .draft2020_12: Self.draft202012Keywords
    }
  }

  private static let draft202012Keywords = KeywordTable(
    [
      Keywords.SchemaKeyword.self,
      Keywords.Vocabulary.self,
      Keywords.Identifier.self,
      Keywords.Reference.self,
      Keywords.Defs.self,
      Keywords.Anchor.self,

      Keywords.DynamicReference.self,
      Keywords.DynamicAnchor.self,
      Keywords.Comment.self,

      Keywords.Title.self,
      Keywords.Description.self,
      Keywords.Default.self,
      Keywords.Deprecated.self,
      Keywords.ReadOnly.self,
      Keywords.WriteOnly.self,
      Keywords.Examples.self,

      Keywords.ContentEncoding.self,
      Keywords.ContentMediaType.self,
      Keywords.ContentSchema.self,

      Keywords.PrefixItems.self,
      Keywords.Items.self,
      Keywords.Contains.self,

      Keywords.Properties.self,
      Keywords.PatternProperties.self,
      Keywords.AdditionalProperties.self,
      Keywords.PropertyNames.self,

      Keywords.AllOf.self,
      Keywords.AnyOf.self,
      Keywords.OneOf.self,
      Keywords.Not.self,

      Keywords.If.self,
      Keywords.Then.self,
      Keywords.Else.self,
      Keywords.DependentSchemas.self,

      Keywords.TypeKeyword.self,
      Keywords.Enum.self,
      Keywords.Constant.self,

      Keywords.MultipleOf.self,
      Keywords.Maximum.self,
      Keywords.ExclusiveMaximum.self,
      Keywords.Minimum.self,
      Keywords.ExclusiveMinimum.self,

      Keywords.MaxLength.self,
      Keywords.MinLength.self,
      Keywords.Pattern.self,
      Keywords.Format.self,

      Keywords.MaxItems.self,
      Keywords.MinItems.self,
      Keywords.UniqueItems.self,
      Keywords.MaxContains.self,
      Keywords.MinContains.self,

      Keywords.MaxProperties.self,
      Keywords.MinProperties.self,
      Keywords.Required.self,
      Keywords.DependentRequired.self,

      Keywords.UnevaluatedItems.self,
      Keywords.UnevaluatedProperties.self,

      Keywords.Definitions.self,
      Keywords.Dependencies.self,
      Keywords.RecursiveAnchor.self,
      Keywords.RecursiveReference.self,
    ]
  )

  /// Loads the meta-schema for this dialect.
  ///
  /// The meta-schema is a schema that describes the structure and rules for
  /// schemas in this dialect. It can be used to validate whether a schema
  /// document is well-formed according to the dialect's specification.
  /// Immutable bundled JSON documents are cached; each call creates a fresh schema and context.
  ///
  /// - Returns: A `Schema` representing the meta-schema for this dialect.
  /// - Throws: `MetaSchemaError` if the meta-schema cannot be loaded.
  public func loadMetaSchema() throws -> Schema {
    let resources: MetaSchemaResources
    switch self {
    case .draft2020_12:
      resources = try Self.draft202012Resources.get()
    }
    return try Schema(
      rawSchema: resources.schema,
      context: .init(dialect: self, remoteSchema: resources.remotes),
      baseURI: resources.baseURI
    )
  }

  /// The meta-schema that schemas are checked against. It's compiled once, because that takes much
  /// longer than checking most schemas.
  var sharedMetaSchema: Schema {
    get throws {
      switch self {
      case .draft2020_12: try Self.draft202012MetaSchema.get()
      }
    }
  }

  private static let draft202012MetaSchema = Result { try Dialect.draft2020_12.loadMetaSchema() }

  private struct MetaSchemaResources: Sendable {
    let schema: JSONValue
    let remotes: [String: JSONValue]
    let baseURI: URL
  }

  private static let draft202012Resources = Result {
    try loadDraft202012Resources()
  }

  private static func loadDraft202012Resources() throws -> MetaSchemaResources {
    func jsonValue(from url: URL) throws -> JSONValue {
      let data = try Data(contentsOf: url)
      return try JSONValue.parse(data)
    }

    guard let baseURI = URL(string: "https://json-schema.org/draft/2020-12/schema") else {
      throw MetaSchemaError.invalidBaseURI
    }

    guard
      let schemaURL = Bundle.jsonSchemaResources.url(
        forResource: "schema",
        withExtension: "json"
      )
    else {
      throw MetaSchemaError.missingResource
    }

    let metaURLs = Bundle.jsonSchemaResources.urls(
      forResourcesWithExtension: "json",
      subdirectory: nil
    )
    let metaDictionary: [String: JSONValue] =
      try metaURLs?
      .reduce(into: [:]) { result, url in
        #if os(macOS) || os(iOS) || os(watchOS) || os(tvOS) || os(visionOS)
          guard !url.lastPathComponent.hasPrefix("schema") else { return }
          let value = try jsonValue(from: url)
          let uriString =
            "meta/\(url.lastPathComponent.replacingOccurrences(of: ".json", with: ""))"
        #else
          guard url.lastPathComponent?.hasPrefix("schema") == false else { return }
          let value = try jsonValue(from: url as URL)
          let uriString =
            "meta/\(url.lastPathComponent?.replacingOccurrences(of: ".json", with: "") ?? "")"
        #endif
        if let key = URL(string: uriString, relativeTo: baseURI)?.absoluteString {
          result[key] = value
        }
      } ?? [:]
    return try MetaSchemaResources(
      schema: jsonValue(from: schemaURL),
      remotes: metaDictionary,
      baseURI: baseURI
    )
  }

  /// Validates a raw schema against this dialect's meta-schema.
  ///
  /// This method validates the provided schema against the meta-schema for the dialect
  /// to ensure the schema is well-formed according to the dialect's specification. The
  /// meta-schema is loaded and compiled the first time.
  ///
  /// - Parameter schema: The raw schema to validate, represented as a `JSONValue`.
  /// - Returns: A `ValidationResult` indicating whether the schema is valid.
  /// - Throws: An error if the meta-schema cannot be loaded.
  ///
  /// Example:
  /// ```swift
  /// let rawSchema: JSONValue = [
  ///   "type": "object",
  ///   "properties": [
  ///     "name": ["type": "string"]
  ///   ]
  /// ]
  /// let result = try Dialect.draft2020_12.validateSchema(rawSchema)
  /// print(result.isValid) // true
  /// ```
  public func validateSchema(_ schema: JSONValue) throws -> ValidationResult {
    try sharedMetaSchema.validate(schema)
  }
}

public enum MetaSchemaError: Error {
  case invalidBaseURI
  case missingResource
}
