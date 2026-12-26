import Foundation

/// Collects the annotations of a result in the order they were made.
///
/// A schema that several references lead to can annotate the same location more than once. Its
/// annotations are reported once, in place of the first one.
struct AnnotationContainer {
  /// Identifies annotations by the keyword that made them and what they are about.
  private struct Source: Hashable {
    let keyword: Int
    let instanceLocation: Int
  }

  /// Where a keyword is. Different pointers can lead to the same one, so its absolute location
  /// comes first.
  private enum KeywordLocation: Hashable {
    case absolute(String)
    case relative(JSONPointer)
  }

  private(set) var annotations: [any AnyAnnotation] = []
  private let mayRepeat: Bool
  /// Where the annotation of each source is.
  private var positions: [Source: Int] = [:]
  /// A number for each keyword. A schema that was compiled more than once has several objects for
  /// the same one, but comparing locations takes a lot longer.
  private var numbers: [ObjectIdentifier: Int] = [:]
  private var numbersByLocation: [KeywordLocation: Int] = [:]

  init(mayRepeat: Bool = true) {
    self.mayRepeat = mayRepeat
  }

  /// Adds an annotation that a keyword made about the part of the instance with some number.
  mutating func insert(
    _ annotation: any AnyAnnotation,
    from keyword: AnyObject,
    about instanceLocation: Int
  ) {
    if mayRepeat {
      let source = Source(
        keyword: number(of: keyword, annotation: annotation),
        instanceLocation: instanceLocation
      )
      if let position = positions[source] {
        let existing = annotations[position]
        if existing.jsonValue != annotation.jsonValue,
          let merged = existing.merged(with: annotation)
        {
          annotations[position] = merged
        }
        return
      }
      positions[source] = annotations.count
    }
    annotations.append(annotation)
  }

  private mutating func number(of keyword: AnyObject, annotation: any AnyAnnotation) -> Int {
    if let known = numbers[ObjectIdentifier(keyword)] { return known }
    let location: KeywordLocation =
      if let url = annotation.absoluteSchemaLocation {
        .absolute(url.absoluteString)
      } else {
        .relative(annotation.schemaLocation)
      }
    let number = numbersByLocation[location] ?? numbersByLocation.count
    numbersByLocation[location] = number
    numbers[ObjectIdentifier(keyword)] = number
    return number
  }
}
