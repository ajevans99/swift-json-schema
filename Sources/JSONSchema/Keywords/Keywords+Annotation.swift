import Foundation
import OrderedCollections

package protocol AnnotationProducingKeyword: Keyword {
  /// The type of the annoation value that can be produced as a result of this applying this keyword during validaiton.
  associatedtype AnnotationValue: AnnotationValueConvertible
}

/// A keyword with a definition that can leave an annotation.
protocol DefinedAnnotatingKeyword: AnnotationProducingKeyword, AnnotatingKeyword {
  func annotationValue(
    _ value: EvaluationLog.Annotation.Value,
    of instance: JSONValue,
    in log: EvaluationLog
  ) -> AnnotationValue
}

extension DefinedAnnotatingKeyword {
  var annotationLocation: KeywordContext.Location {
    context.annotationLocation(of: self, named: Self.name)
  }

  func makeAnnotation(
    _ value: EvaluationLog.Annotation.Value,
    of instance: JSONValue,
    at location: JSONPointer,
    from source: KeywordContext.Location,
    in log: EvaluationLog
  ) -> any AnyAnnotation {
    Annotation<Self>(
      instanceLocation: location,
      source: source,
      value: annotationValue(value, of: instance, in: log)
    )
  }

  func jsonValue(
    _ value: EvaluationLog.Annotation.Value,
    of instance: JSONValue,
    in log: EvaluationLog
  ) -> JSONValue {
    annotationValue(value, of: instance, in: log).value
  }
}

extension DefinedAnnotatingKeyword where AnnotationValue == JSONValue {
  /// These keywords annotate instances with their own value.
  func annotationValue(
    _ value: EvaluationLog.Annotation.Value,
    of instance: JSONValue,
    in log: EvaluationLog
  ) -> JSONValue { self.value }
}

extension DefinedAnnotatingKeyword where AnnotationValue == Bool {
  func annotationValue(
    _ value: EvaluationLog.Annotation.Value,
    of instance: JSONValue,
    in log: EvaluationLog
  ) -> Bool { true }
}

extension DefinedAnnotatingKeyword where AnnotationValue == OrderedSet<JSONKey> {
  func annotationValue(
    _ value: EvaluationLog.Annotation.Value,
    of instance: JSONValue,
    in log: EvaluationLog
  ) -> OrderedSet<JSONKey> {
    guard case .object(let members) = instance else { return [] }
    if case .all = value { return members.keys }
    return OrderedSet(log.positions(value).map { members.keys[Int($0)] })
  }

  func jsonValue(
    _ value: EvaluationLog.Annotation.Value,
    of instance: JSONValue,
    in log: EvaluationLog
  ) -> JSONValue {
    guard case .object(let members) = instance else { return [] }
    if case .all = value { return .array(members.keys.map { .string($0.rawValue) }) }
    return .array(log.positions(value).map { .string(members.keys[Int($0)].rawValue) })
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

  var annotationLocation: KeywordContext.Location {
    context.annotationLocation(of: self, named: name)
  }

  func makeAnnotation(
    _ value: EvaluationLog.Annotation.Value,
    of instance: JSONValue,
    at location: JSONPointer,
    from source: KeywordContext.Location,
    in log: EvaluationLog
  ) -> any AnyAnnotation {
    UnknownAnnotation(
      keyword: name,
      instanceLocation: location,
      schemaLocation: source.pointer,
      absoluteSchemaLocation: source.url,
      jsonValue: self.value
    )
  }

  func jsonValue(
    _ value: EvaluationLog.Annotation.Value,
    of instance: JSONValue,
    in log: EvaluationLog
  ) -> JSONValue { self.value }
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
