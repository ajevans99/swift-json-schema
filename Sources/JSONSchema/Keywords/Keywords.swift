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
      let metaSchema =
        context.context.remoteSchemaStorage[schemaURI]?.object
        ?? (schema[Identifier.name]?.string == schemaURI ? schema : nil)
      return metaSchema?[Vocabulary.name].map { Vocabulary(value: $0, context: context) }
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
