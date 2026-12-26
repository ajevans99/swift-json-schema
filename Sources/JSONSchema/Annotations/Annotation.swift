import Foundation

/// A class so that boxing it as an ``AnyAnnotation`` and copying it into every ancestor
/// container costs a retain, rather than a copy of each field.
final class Annotation<Keyword: AnnotationProducingKeyword>: Sendable {
  let keyword: KeywordIdentifier
  let instanceLocation: JSONPointer
  let schemaLocation: JSONPointer
  let absoluteSchemaLocation: URL?
  let value: Keyword.AnnotationValue

  init(
    keyword: KeywordIdentifier,
    instanceLocation: JSONPointer,
    schemaLocation: JSONPointer,
    absoluteSchemaLocation: URL? = nil,
    value: Keyword.AnnotationValue
  ) {
    self.keyword = keyword
    self.instanceLocation = instanceLocation
    self.schemaLocation = schemaLocation
    self.absoluteSchemaLocation = absoluteSchemaLocation
    self.value = value
  }

  init(keyword: Keyword, instanceLocation: JSONPointer, value: Keyword.AnnotationValue) {
    let name = type(of: keyword).name
    let location = keyword.context.annotationLocation(of: keyword, named: name)
    self.keyword = name
    self.instanceLocation = instanceLocation
    self.schemaLocation = location.pointer
    self.absoluteSchemaLocation = location.url
    self.value = value
  }
}

// Reflection prints a class as only its type name, so present the fields as a struct to keep
// descriptions and dumps identical to what the value-type annotation produced.
extension Annotation: CustomReflectable {
  var customMirror: Mirror {
    Mirror(
      self,
      children: [
        "keyword": keyword,
        "instanceLocation": instanceLocation,
        "schemaLocation": schemaLocation,
        "absoluteSchemaLocation": absoluteSchemaLocation as Any,
        "value": value,
      ],
      displayStyle: .struct
    )
  }
}

public protocol AnyAnnotation: Sendable {
  var keyword: KeywordIdentifier { get }
  var instanceLocation: JSONPointer { get }
  var schemaLocation: JSONPointer { get }
  var absoluteSchemaLocation: URL? { get }
  var jsonValue: JSONValue { get }

  func merged(with other: AnyAnnotation) -> AnyAnnotation?
}

extension Annotation: AnyAnnotation where Keyword.AnnotationValue: AnnotationValueConvertible {
  var jsonValue: JSONValue {
    self.value.value
  }
}

extension Annotation {
  /// Merges two annotations that share an instance location and keyword type.
  ///
  /// Validation-time aggregates keep the first source location. The container
  /// separately preserves each source record for public annotation output.
  func merged(with other: AnyAnnotation) -> AnyAnnotation? {
    guard let otherAnnotation = other as? Annotation<Keyword> else {
      return nil
    }

    let mergedValue = self.value.merged(with: otherAnnotation.value)

    return Annotation<Keyword>(
      keyword: self.keyword,
      instanceLocation: self.instanceLocation,
      schemaLocation: self.schemaLocation,
      absoluteSchemaLocation: self.absoluteSchemaLocation ?? otherAnnotation.absoluteSchemaLocation,
      value: mergedValue
    )
  }
}
