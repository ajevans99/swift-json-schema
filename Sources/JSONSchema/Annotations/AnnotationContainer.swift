import Foundation

/// Collects the annotations of a result in the order they were made.
///
/// A schema that several references lead to can annotate the same location more than once. Its
/// annotations are reported once, in place of the first one.
package struct AnnotationContainer: Sendable {
  /// Identifies annotations by the keyword that made them and what they are about.
  ///
  /// Different pointers can lead to the same keyword, so its absolute location comes first.
  private struct Source: Hashable {
    enum Location: Hashable {
      case absolute(URL)
      case relative(JSONPointer)
    }

    let keyword: KeywordIdentifier
    let location: Location
    let instanceLocation: JSONPointer

    init(_ annotation: any AnyAnnotation) {
      keyword = annotation.keyword
      location =
        annotation.absoluteSchemaLocation.map(Location.absolute)
        ?? .relative(annotation.schemaLocation)
      instanceLocation = annotation.instanceLocation
    }
  }

  private(set) var annotations: [any AnyAnnotation] = []
  /// Where the annotation of each source is, unless there can't be repeated ones.
  private var positions: [Source: Int]?

  init(mayRepeat: Bool = true) {
    positions = mayRepeat ? [:] : nil
  }

  mutating func insert(_ annotation: any AnyAnnotation) {
    if positions != nil {
      let source = Source(annotation)
      if let position = positions?[source] {
        let existing = annotations[position]
        if existing.jsonValue != annotation.jsonValue,
          let merged = existing.merged(with: annotation)
        {
          annotations[position] = merged
        }
        return
      }
      positions?[source] = annotations.count
    }
    annotations.append(annotation)
  }
}
