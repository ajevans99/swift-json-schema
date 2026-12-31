import Foundation

// swift-format-ignore: AlwaysUseLowerCamelCase
public enum Dialect: String, Hashable, Sendable {
  case draft2020_12 = "https://json-schema.org/draft/2020-12/schema"
  case draft7 = "http://json-schema.org/draft-07/schema#"

  /// Matches a `$schema` or `$ref` value, with or without an empty fragment.
  init?(uri: String) {
    switch uri.hasSuffix("#") ? String(uri.dropLast()) : uri {
    case Self.draft2020_12.metaSchemaURI: self = .draft2020_12
    case Self.draft7.metaSchemaURI: self = .draft7
    default: return nil
    }
  }

  /// The meta-schema's URI without an empty fragment.
  var metaSchemaURI: String {
    switch self {
    case .draft2020_12: "https://json-schema.org/draft/2020-12/schema"
    case .draft7: "http://json-schema.org/draft-07/schema"
    }
  }

  /// Whether schemas in this dialect declare vocabularies with `$vocabulary`.
  var hasVocabularies: Bool {
    switch self {
    case .draft2020_12: true
    case .draft7: false
    }
  }

  /// Whether the meta-schema references its own root, as draft 7's `"$ref": "#"` does. Such
  /// references resolve within the loaded meta-schema instead of loading another copy each time.
  var metaSchemaReferencesItself: Bool {
    switch self {
    case .draft2020_12: false
    case .draft7: true
    }
  }

  /// Whether `$ref` causes every sibling keyword to be ignored.
  var referenceOverridesSiblings: Bool {
    switch self {
    case .draft2020_12: false
    case .draft7: true
    }
  }

  /// The vocabularies supported by this dialect.
  package var supportedVocabularies: Set<String> {
    switch self {
    case .draft2020_12:
      [
        "https://json-schema.org/draft/2020-12/vocab/core",
        "https://json-schema.org/draft/2020-12/vocab/applicator",
        "https://json-schema.org/draft/2020-12/vocab/unevaluated",
        "https://json-schema.org/draft/2020-12/vocab/validation",
        "https://json-schema.org/draft/2020-12/vocab/meta-data",
        "https://json-schema.org/draft/2020-12/vocab/format-annotation",
        "https://json-schema.org/draft/2020-12/vocab/content",
      ]
    case .draft7:
      []
    }
  }

  /// Returns keywords filtered by active vocabularies. If no active vocabularies are specified, returns all keywords.
  func keywords(activeVocabularies: Set<String>? = nil) -> [any Keyword.Type] {
    let allKeywords = keywords

    guard let activeVocabs = activeVocabularies, !activeVocabs.isEmpty else {
      return allKeywords
    }

    return allKeywords.filter { keywordType in
      let vocabularyURI = keywordType.vocabulary
      // Include keywords that have no vocabulary (empty string) or whose vocabulary is active
      return vocabularyURI.isEmpty || activeVocabs.contains(vocabularyURI)
    }
  }

  /// The supported keywords by dialect.
  /// Order matters as some keywords require annoation results of others.
  /// In the future, keywords should define their own dependencies and order should be determined by a dependency graph algorithm.
  var keywords: [any Keyword.Type] {
    switch self {
    case .draft2020_12:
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
    case .draft7:
      [
        Keywords.SchemaKeyword.self,
        Keywords.Draft7.Identifier.self,
        Keywords.Reference.self,
        Keywords.Draft7.Definitions.self,
        Keywords.Draft7.Defs.self,
        Keywords.Comment.self,

        Keywords.Title.self,
        Keywords.Description.self,
        Keywords.Default.self,
        Keywords.ReadOnly.self,
        Keywords.WriteOnly.self,
        Keywords.Examples.self,

        Keywords.ContentEncoding.self,
        Keywords.ContentMediaType.self,

        Keywords.Draft7.Items.self,
        Keywords.Draft7.AdditionalItems.self,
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
        Keywords.Draft7.Dependencies.self,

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

        Keywords.MaxProperties.self,
        Keywords.MinProperties.self,
        Keywords.Required.self,
      ]
    }
  }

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
    try loadMetaSchema(preparingDiagnostics: false)
  }

  /// The diagnostic binder owns a fresh context for bundled raw resources.
  /// Do not freeze a legacy meta-schema context that escaped to a caller.
  func loadMetaSchema(preparingDiagnostics: Bool) throws -> Schema {
    let resources: MetaSchemaResources
    switch self {
    case .draft2020_12:
      resources = try Self.draft202012Resources.get()
    case .draft7:
      resources = try Self.draft7Resources.get()
    }
    return try Schema(
      rawSchema: resources.schema,
      context: .init(
        dialect: self,
        remoteSchema: resources.remotes,
        formatValidators: [],
        preparesDecisionPlan: false,
        collectsResourceIdentities: preparingDiagnostics,
        preparesDiagnosticLocations: preparingDiagnostics
      ),
      baseURI: resources.baseURI
    )
  }

  private struct MetaSchemaResources: Sendable {
    let schema: JSONValue
    let remotes: [String: JSONValue]
    let baseURI: URL
  }

  private static let draft202012Resources = Result {
    let vocabularies = Dialect.draft2020_12.supportedVocabularies.map {
      String($0.split(separator: "/").last!)
    }
    let remotes = try vocabularies.reduce(into: [String: JSONValue]()) { result, name in
      result["https://json-schema.org/draft/2020-12/meta/\(name)"] = try bundledJSON(named: name)
    }
    return try MetaSchemaResources(
      schema: bundledJSON(named: "schema"),
      remotes: remotes,
      baseURI: baseURI(for: .draft2020_12)
    )
  }

  private static let draft7Resources = Result {
    try MetaSchemaResources(
      schema: bundledJSON(named: "draft-07"),
      remotes: [:],
      baseURI: baseURI(for: .draft7)
    )
  }

  private static func baseURI(for dialect: Dialect) throws -> URL {
    guard let url = URL(string: dialect.metaSchemaURI) else {
      throw MetaSchemaError.invalidBaseURI
    }
    return url
  }

  /// SwiftPM flattens processed resources, so every bundled file name must be unique.
  private static func bundledJSON(named name: String) throws -> JSONValue {
    guard let url = Bundle.jsonSchemaResources.url(forResource: name, withExtension: "json") else {
      throw MetaSchemaError.missingResource
    }
    return try JSONValue.parse(Data(contentsOf: url))
  }

  /// Validates a raw schema against this dialect's meta-schema.
  ///
  /// This method loads the meta-schema for the dialect and validates the provided
  /// schema against it to ensure the schema is well-formed according to the
  /// dialect's specification.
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
    let metaSchema = try loadMetaSchema()
    return metaSchema.validate(schema)
  }
}

public enum MetaSchemaError: Error {
  case invalidBaseURI
  case missingResource
}
