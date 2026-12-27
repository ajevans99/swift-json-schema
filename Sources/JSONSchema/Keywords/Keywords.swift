import Foundation

/// Namespace for `Keyword` definitions.
package enum Keywords {
  /// https://json-schema.org/draft/2020-12/json-schema-core#name-the-schema-keyword
  package struct SchemaKeyword: CoreKeyword {
    package static let name = "$schema"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }

    func processIdentifier(into context: inout Context) { context.dialect = .draft2020_12 }

    /// The `$vocabulary` of the meta-schema this keyword names, which governs `schema`.
    ///
    /// A meta-schema that names itself is governed by its own `$vocabulary`.
    func metaSchemaVocabulary(for schema: JSONValue.Object) -> Vocabulary? {
      guard let schemaURI = value.string else { return nil }
      let vocabulary =
        if let metaSchema = context.context.remoteSchemaStorage[schemaURI] {
          metaSchema.object?[Vocabulary.name]
        } else if let ownVocabulary = schema[Vocabulary.name], names(schema, as: schemaURI) {
          ownVocabulary
        } else {
          nil as JSONValue?
        }
      return vocabulary.map { Vocabulary(value: $0, context: context) }
    }

    /// Whether `schemaURI` identifies `schema`, by its `$id` or by the URI it was loaded from.
    ///
    /// A nonempty fragment is taken to identify a subschema instead.
    private func names(_ schema: JSONValue.Object, as schemaURI: String) -> Bool {
      let resource: URL? =
        if let id = schema[Identifier.name]?.string {
          URL(string: id, relativeTo: context.uri)
        } else {
          context.location.dropLast().isRoot ? context.uri : nil
        }
      guard let schemaURL = URL(string: schemaURI), schemaURL.fragment?.isEmpty ?? true,
        let resource = resource?.withoutFragment,
        let metaSchema = schemaURL.withoutFragment
      else { return false }
      return resource.absoluteString == metaSchema.absoluteString
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-core#name-the-vocabulary-keyword
  package struct Vocabulary: CoreKeyword {
    package static let name = "$vocabulary"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }

    /// Validates that all required vocabularies are supported
    func validateVocabularies() throws(SchemaIssue) {
      guard let vocabObject = value.object else {
        throw .invalidVocabularyFormat
      }

      let supportedVocabularies = context.context.dialect.supportedVocabularies

      for (vocabularyURI, required) in vocabObject {
        guard let isRequired = required.boolean else {
          throw .invalidVocabularyFormat
        }

        if isRequired && !supportedVocabularies.contains(vocabularyURI.rawValue) {
          throw .unsupportedRequiredVocabulary(vocabularyURI.rawValue)
        }
      }
    }

    /// Returns the set of active vocabularies (those listed with any value, true or false)
    func getActiveVocabularies() -> Set<String>? {
      guard let vocabObject = value.object else {
        return nil
      }

      var activeVocabularies = Set<String>()
      for (vocabularyURI, _) in vocabObject {
        activeVocabularies.insert(vocabularyURI.rawValue)
      }

      return activeVocabularies
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-core#name-comments-with-comment
  package struct Comment: CoreKeyword {
    package static let name = "$comment"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }
  }
}
