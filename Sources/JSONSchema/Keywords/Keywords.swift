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

    /// The vocabularies that a metaschema declares, if it is known.
    static func vocabularies(of metaSchema: JSONValue, in context: Context) -> Set<String>? {
      guard let uri = metaSchema.string,
        let vocabularies = context.remoteSchemaStorage[uri]?.object?[Vocabulary.name]?.object
      else { return nil }
      return Set(vocabularies.keys.map(\.rawValue))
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

    /// The vocabularies that are listed, required or not. All required ones must be supported.
    static func vocabularies(
      in value: JSONValue,
      dialect: Dialect
    ) throws(SchemaIssue) -> Set<String> {
      guard let vocabularies = value.object else { throw .invalidVocabularyFormat }

      for (uri, required) in vocabularies {
        guard let isRequired = required.boolean else { throw .invalidVocabularyFormat }
        if isRequired && !dialect.supportedVocabularies.contains(uri.rawValue) {
          throw .unsupportedRequiredVocabulary(uri.rawValue)
        }
      }
      return Set(vocabularies.keys.map(\.rawValue))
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
