public enum SchemaIssue: Error, Equatable {
  case schemaShouldBeBooleanOrObject
  case unsupportedRequiredVocabulary(String)
  case invalidVocabularyFormat
  case missingRootRawSchema
  /// More than one supplied format validator uses this name.
  case duplicateFormatName(String)
}
