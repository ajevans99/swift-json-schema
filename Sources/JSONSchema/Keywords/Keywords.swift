import Foundation

/// Namespace for `Keyword` definitions.
package enum Keywords {
  /// https://json-schema.org/draft/2020-12/json-schema-core#name-the-schema-keyword
  package final class SchemaKeyword: CoreKeyword {
    package static let name = "$schema"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }

    /// The `$vocabulary` of the meta-schema that the value of the keyword names, which governs
    /// `schema`.
    ///
    /// A meta-schema that names itself is governed by its own `$vocabulary`.
    static func metaSchemaVocabulary(
      _ value: JSONValue,
      for schema: JSONValue.Object,
      at position: SchemaPosition,
      in base: SchemaResource,
      context: Context
    ) -> JSONValue? {
      guard let schemaURI = value.string else { return nil }
      if let metaSchema = context.remoteSchemaStorage[schemaURI] {
        return metaSchema.object?[Vocabulary.name]
      }
      guard let ownVocabulary = schema[Vocabulary.name],
        names(schema, as: schemaURI, at: position, in: base)
      else { return nil }
      return ownVocabulary
    }

    /// Whether `schemaURI` identifies `schema`, by its `$id` or by the URI it was loaded from.
    ///
    /// A nonempty fragment is taken to identify a subschema instead.
    private static func names(
      _ schema: JSONValue.Object,
      as schemaURI: String,
      at position: SchemaPosition,
      in base: SchemaResource
    ) -> Bool {
      let resource: URL? =
        if let id = schema[Identifier.name]?.string {
          URL(string: id, relativeTo: base.uri)
        } else {
          position.isRoot ? base.uri : nil
        }
      guard let schemaURL = URL(string: schemaURI), schemaURL.fragment?.isEmpty ?? true,
        let resource = resource?.withoutFragment,
        let metaSchema = schemaURL.withoutFragment
      else { return false }
      return resource.absoluteString == metaSchema.absoluteString
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-core#name-the-vocabulary-keyword
  package final class Vocabulary: CoreKeyword {
    package static let name = "$vocabulary"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }

    /// Checks that all required vocabularies are supported.
    static func validate(_ value: JSONValue, for dialect: Dialect) throws(SchemaIssue) {
      guard let vocabularies = value.object else { throw .invalidVocabularyFormat }

      for (uri, required) in vocabularies {
        guard let isRequired = required.boolean else { throw .invalidVocabularyFormat }
        if isRequired && !dialect.supportedVocabularies.contains(uri.rawValue) {
          throw .unsupportedRequiredVocabulary(uri.rawValue)
        }
      }
    }

    /// The vocabularies that are listed, required or not.
    static func activeVocabularies(in value: JSONValue) -> Set<String>? {
      value.object.map { Set($0.keys.map(\.rawValue)) }
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-core#name-comments-with-comment
  package final class Comment: CoreKeyword {
    package static let name = "$comment"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }
  }
}
