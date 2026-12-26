/// https://json-schema.org/draft/2020-12/meta/meta-data
protocol MetadataKeyword: AnnotationProducingKeyword, AnnotatingKeyword
where AnnotationValue == JSONValue {}

extension MetadataKeyword {
  package static var vocabulary: String {
    "https://json-schema.org/draft/2020-12/vocab/meta-data"
  }

  package var onlyAnnotates: Bool { true }

  package func evaluate(
    _ instance: JSONValue,
    beside siblings: inout SiblingResults,
    in evaluation: inout Evaluation
  ) -> Evaluation.Outcome {
    evaluation.annotate(self)
    return .valid
  }
}

protocol ContentKeyword: AnnotationProducingKeyword, AnnotatingKeyword
where AnnotationValue == JSONValue {}

extension ContentKeyword {
  package static var vocabulary: String {
    "https://json-schema.org/draft/2020-12/vocab/content"
  }

  package var onlyAnnotates: Bool { true }

  package func evaluate(
    _ instance: JSONValue,
    beside siblings: inout SiblingResults,
    in evaluation: inout Evaluation
  ) -> Evaluation.Outcome {
    if case .string = instance { evaluation.annotate(self) }
    return .valid
  }
}

extension Keywords {
  package final class Title: MetadataKeyword {
    package static let name = "title"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }
  }

  package final class Description: MetadataKeyword {
    package static let name = "description"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }
  }

  package final class Default: MetadataKeyword {
    package static let name = "default"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }
  }

  package final class Deprecated: MetadataKeyword {
    package static let name = "deprecated"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }
  }

  package final class ReadOnly: MetadataKeyword {
    package static let name = "readOnly"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }
  }

  package final class WriteOnly: MetadataKeyword {
    package static let name = "writeOnly"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }
  }

  package final class Examples: MetadataKeyword {
    package static let name = "examples"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }
  }
}

extension Keywords {
  package final class ContentEncoding: ContentKeyword {
    package static let name = "contentEncoding"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }
  }

  package final class ContentMediaType: ContentKeyword {
    package static let name = "contentMediaType"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      guard case .string = instance else { return .valid }
      siblings.hasMediaType = true
      evaluation.annotate(self)
      return .valid
    }
  }

  package final class ContentSchema: ContentKeyword {
    package static let name = "contentSchema"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      // It describes nothing without a media type.
      if siblings.hasMediaType { evaluation.annotate(self) }
      return .valid
    }
  }
}
