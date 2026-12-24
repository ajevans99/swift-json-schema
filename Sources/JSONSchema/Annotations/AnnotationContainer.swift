import Foundation
import OrderedCollections

package struct AnnotationContainer: Sendable {
  /// Keys are hashed once, when created. Annotations are re-inserted into every
  /// ancestor container, and hashing a URL and a pointer each time dominated validation.
  /// They are immutable reference types because copying a key into each ancestor's tables
  /// would otherwise retain every field.
  final class AnnotationKey: Hashable, Sendable {
    let keywordType: ObjectIdentifier
    let keyword: KeywordIdentifier
    let instanceLocation: JSONPointer
    private let cachedHash: Int

    init(keywordType: ObjectIdentifier, keyword: KeywordIdentifier, instanceLocation: JSONPointer) {
      self.keywordType = keywordType
      self.keyword = keyword
      self.instanceLocation = instanceLocation
      var hasher = Hasher()
      hasher.combine(keywordType)
      hasher.combine(keyword)
      hasher.combine(instanceLocation)
      cachedHash = hasher.finalize()
    }

    func hash(into hasher: inout Hasher) {
      hasher.combine(cachedHash)
    }

    static func == (lhs: AnnotationKey, rhs: AnnotationKey) -> Bool {
      lhs === rhs
        || lhs.cachedHash == rhs.cachedHash && lhs.keywordType == rhs.keywordType
          && lhs.keyword == rhs.keyword && lhs.instanceLocation == rhs.instanceLocation
    }
  }

  private final class SourceKey: Hashable, Sendable {
    enum Location: Hashable {
      case absolute(URL)
      case relative(JSONPointer)
    }

    let annotation: AnnotationKey
    let location: Location
    private let cachedHash: Int

    init(annotation: AnnotationKey, location: Location) {
      self.annotation = annotation
      self.location = location
      var hasher = Hasher()
      hasher.combine(annotation)
      hasher.combine(location)
      cachedHash = hasher.finalize()
    }

    func hash(into hasher: inout Hasher) {
      hasher.combine(cachedHash)
    }

    static func == (lhs: SourceKey, rhs: SourceKey) -> Bool {
      lhs === rhs
        || lhs.cachedHash == rhs.cachedHash && lhs.annotation == rhs.annotation
          && lhs.location == rhs.location
    }
  }

  // Source records in the order they were first inserted — the validation traversal
  // order, rather than randomized Dictionary iteration order. Required for #149.
  // They are parallel arrays so `allAnnotations()` can hand out the record array without
  // copying it, and so merging can reuse each record's precomputed key.
  private var sources: [SourceKey] = []
  private var records: [AnyAnnotation] = []
  private var positions: [SourceKey: Int] = [:]
  private var aggregates: [AnnotationKey: AnyAnnotation] = [:]

  package init() {}

  mutating func insert<K: AnnotationProducingKeyword>(
    keyword: K,
    at instanceLocation: JSONPointer,
    value: K.AnnotationValue
  ) {
    let annotation = Annotation<K>(
      keyword: keyword,
      instanceLocation: instanceLocation,
      value: value
    )
    insert(annotation)
  }

  mutating func insert<K: AnnotationProducingKeyword>(_ annotation: Annotation<K>) {
    let key = AnnotationKey(
      keywordType: ObjectIdentifier(K.self),
      keyword: annotation.keyword,
      instanceLocation: annotation.instanceLocation
    )
    insert(annotation, for: key)
  }

  mutating func insertUnknown(
    keyword: KeywordIdentifier,
    context: KeywordContext,
    at instanceLocation: JSONPointer,
    value: JSONValue
  ) {
    let annotation = UnknownAnnotation(
      keyword: keyword,
      instanceLocation: instanceLocation,
      schemaLocation: context.location,
      absoluteSchemaLocation: context.absoluteKeywordLocation(),
      jsonValue: value
    )
    insert(
      annotation,
      for: AnnotationKey(
        keywordType: ObjectIdentifier(UnknownAnnotation.self),
        keyword: keyword,
        instanceLocation: instanceLocation
      )
    )
  }

  private mutating func insert(_ annotation: AnyAnnotation, for key: AnnotationKey) {
    insert(
      annotation,
      source: SourceKey(
        annotation: key,
        location: annotation.absoluteSchemaLocation.map(SourceKey.Location.absolute)
          ?? .relative(annotation.schemaLocation)
      )
    )
  }

  private mutating func insert(_ annotation: AnyAnnotation, source: SourceKey) {
    if let position = positions[source] {
      let existing = records[position]
      if existing.jsonValue != annotation.jsonValue {
        if let merged = existing.merged(with: annotation) {
          records[position] = merged
        } else {
          removeRecord(at: position)
        }
      }
    } else {
      positions[source] = records.count
      sources.append(source)
      records.append(annotation)
    }

    let key = source.annotation
    if let index = aggregates.index(forKey: key) {
      aggregates.values[index] = aggregates.values[index].merged(with: annotation) ?? annotation
    } else {
      aggregates[key] = annotation
    }
  }

  private mutating func removeRecord(at position: Int) {
    sources.remove(at: position)
    records.remove(at: position)
    positions.removeAll(keepingCapacity: true)
    for (position, source) in sources.enumerated() {
      positions[source] = position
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

  func annotation<K: AnnotationProducingKeyword>(
    for keyword: K.Type,
    at instanceLocation: JSONPointer
  ) -> Annotation<K>? {
    let key = AnnotationKey(
      keywordType: ObjectIdentifier(keyword),
      keyword: keyword.name,
      instanceLocation: instanceLocation
    )
    return aggregates[key] as? Annotation<K>
  }

  func allAnnotations() -> [AnyAnnotation] {
    records
  }

  func annotation<K: AnnotationProducingKeyword>(
    for keyword: K.Type,
    at instanceLocation: JSONPointer,
    adjacentTo context: KeywordContext
  ) -> Annotation<K>? {
    let source = SourceKey(
      annotation: AnnotationKey(
        keywordType: ObjectIdentifier(keyword),
        keyword: keyword.name,
        instanceLocation: instanceLocation
      ),
      location: context.absoluteSiblingKeywordLocation(named: keyword.name)
        .map(SourceKey.Location.absolute)
        ?? .relative(context.siblingLocation(named: keyword.name))
    )
    return positions[source].flatMap { records[$0] as? Annotation<K> }
  }

  mutating func merge(_ other: AnnotationContainer) {
    if records.isEmpty {
      sources = other.sources
      records = other.records
      positions = other.positions
      aggregates = other.aggregates
      return
    }
    reserveCapacity(adding: other.records.count)
    for (source, record) in zip(other.sources, other.records) {
      insert(record, source: source)
    }
  }

  /// Grows geometrically, because `reserveCapacity` alone would reallocate on every merge.
  private mutating func reserveCapacity(adding count: Int) {
    let needed = records.count + count
    if records.capacity < needed {
      let capacity = max(needed, records.capacity * 2)
      records.reserveCapacity(capacity)
      sources.reserveCapacity(capacity)
    }
    if positions.capacity < needed {
      positions.reserveCapacity(max(needed, positions.capacity * 2))
    }
  }
}
