import Foundation
import OrderedCollections

package protocol AnnotationProducingKeyword: Keyword {
  /// The type of the annoation value that can be produced as a result of this applying this keyword during validaiton.
  associatedtype AnnotationValue: AnnotationValueConvertible
}

extension AnnotationProducingKeyword where AnnotationValue == JSONValue {
  /// These keywords annotate instances with their own value.
  func makeAnnotation(
    _ value: EvaluationLog.Annotation.Value,
    at location: AnnotatedLocation
  ) -> any AnyAnnotation {
    Annotation<Self>(keyword: self, instanceLocation: location.pointer, value: self.value)
  }
}

extension AnnotationProducingKeyword where AnnotationValue == OrderedSet<JSONKey> {
  func makeAnnotation(
    _ value: EvaluationLog.Annotation.Value,
    at location: AnnotatedLocation
  ) -> any AnyAnnotation {
    Annotation<Self>(
      keyword: self,
      instanceLocation: location.pointer,
      value: location.memberNames(for: value)
    )
  }
}

extension AnnotationProducingKeyword where AnnotationValue == Bool {
  func makeAnnotation(
    _ value: EvaluationLog.Annotation.Value,
    at location: AnnotatedLocation
  ) -> any AnyAnnotation {
    Annotation<Self>(keyword: self, instanceLocation: location.pointer, value: true)
  }
}

/// A keyword without a definition, which annotates instances with its own value.
final class UnknownKeyword: AnnotatingKeyword {
  let name: String
  let value: JSONValue
  let context: KeywordContext

  init(name: String, value: JSONValue, context: KeywordContext) {
    self.name = name
    self.value = value
    self.context = context
  }

  func makeAnnotation(
    _ value: EvaluationLog.Annotation.Value,
    at location: AnnotatedLocation
  ) -> any AnyAnnotation {
    let source = context.annotationLocation(of: self, named: name)
    return UnknownAnnotation(
      keyword: name,
      instanceLocation: location.pointer,
      schemaLocation: source.pointer,
      absoluteSchemaLocation: source.url,
      jsonValue: self.value
    )
  }
}

private struct UnknownAnnotation: AnyAnnotation {
  let keyword: KeywordIdentifier
  let instanceLocation: JSONPointer
  let schemaLocation: JSONPointer
  let absoluteSchemaLocation: URL?
  let jsonValue: JSONValue

  func merged(with other: AnyAnnotation) -> AnyAnnotation? {
    other as? Self
  }
}

package protocol AnnotationValueConvertible: Sendable, Equatable {
  var value: JSONValue { get }

  func merged(with other: Self) -> Self
}

extension JSONValue: AnnotationValueConvertible {
  package var value: JSONValue {
    self
  }

  package func merged(with other: JSONValue) -> JSONValue {
    switch (self, other) {
    case (.array(let lhs), .array(let rhs)):
      .array(lhs + rhs)
    case (.object(let lhs), .object(let rhs)):
      .object(lhs.merging(rhs, uniquingKeysWith: { $1 }))
    default:
      other
    }
  }
}
