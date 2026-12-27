import Foundation

extension EvaluationReport {
  /// Makes something from each annotation in the log, in the order they were made.
  ///
  /// A schema that several references lead to can annotate the same location more than once. Its
  /// annotations are reported once, in place of the first one. If they have different values,
  /// `replace` gets what was made of the first one, and an annotation with all of the values.
  func mapAnnotations<Element>(
    of log: EvaluationLog,
    _ transform: (LoggedAnnotation) -> Element,
    replace: (inout Element, any AnyAnnotation) -> Void
  ) -> [Element] {
    var elements: [Element] = []
    elements.reserveCapacity(log.annotations.count)
    guard log.mayRepeatAnnotations else {
      for annotation in log.annotations {
        let keyword = annotation.keyword
        elements.append(
          transform(
            LoggedAnnotation(
              keyword: keyword,
              location: keyword.annotationLocation,
              value: annotation.value,
              path: annotation.path
            )
          )
        )
      }
      return elements
    }

    var index = AnnotationIndex(paths: log.paths, count: log.annotations.count)
    var repetitions: [(first: Int, position: Int)] = []
    for (position, annotation) in log.annotations.enumerated() {
      let keyword = annotation.keyword
      let source = index.source(of: keyword, at: keyword.annotationLocation)
      let first = index.firstPosition(from: source, about: annotation.path, orElse: position)
      if first < position {
        repetitions.append((first, position))
      } else {
        elements.append(
          transform(
            LoggedAnnotation(
              keyword: keyword,
              location: index.sources[source].location,
              value: annotation.value,
              path: annotation.path
            )
          )
        )
      }
    }
    guard !repetitions.isEmpty else { return elements }

    // Repetitions don't have an element.
    var skipped = 0
    for (position, annotation) in merge(repetitions, in: log).sorted(by: { $0.key < $1.key }) {
      while skipped < repetitions.count, repetitions[skipped].position < position { skipped += 1 }
      replace(&elements[position - skipped], annotation)
    }
    return elements
  }

  /// Merges annotations with other ones that repeat them with different values.
  private func merge(
    _ repetitions: [(first: Int, position: Int)],
    in log: EvaluationLog
  ) -> [Int: any AnyAnnotation] {
    var merged: [Int: any AnyAnnotation] = [:]
    var locations = instanceLocations(in: log)
    func makeAnnotation(_ annotation: EvaluationLog.Annotation) -> any AnyAnnotation {
      let (location, instance) = locations[annotation.path]
      return annotation.keyword.makeAnnotation(
        annotation.value,
        of: instance,
        at: location,
        from: annotation.keyword.annotationLocation,
        in: log
      )
    }
    for (first, position) in repetitions {
      let annotation = log.annotations[first]
      let repetition = log.annotations[position]
      if merged[first] == nil, annotation.isCertainlyEqual(to: repetition) { continue }
      let existing = merged[first] ?? makeAnnotation(annotation)
      let other = makeAnnotation(repetition)
      if existing.jsonValue != other.jsonValue, let result = existing.merged(with: other) {
        merged[first] = result
      }
    }
    return merged
  }
}

/// An annotation in a log, and where its keyword is.
struct LoggedAnnotation {
  let keyword: any AnnotatingKeyword
  let location: KeywordContext.Location
  let value: EvaluationLog.Annotation.Value
  let path: Int32
}

extension EvaluationLog.Annotation {
  /// Whether there is no need to compare the value with that of another annotation about the same
  /// instance.
  fileprivate func isCertainlyEqual(to other: Self) -> Bool {
    guard keyword === other.keyword else { return false }
    return switch (value, other.value) {
    case (.keywordValue, .keywordValue), (.all, .all): true
    default: false
    }
  }
}

/// Finds the first annotation that a keyword made about a location.
///
/// Keywords are told apart by their objects, which have to outlive the index.
struct AnnotationIndex {
  struct Source {
    let location: KeywordContext.Location
    /// The same number as that of an earlier source if both are the same keyword of a schema that
    /// was compiled more than once.
    let number: Int
    fileprivate let type: ObjectIdentifier
  }

  /// Where a keyword is. Different pointers can lead to the same one, so its absolute location
  /// comes first.
  private struct KeywordLocation: Hashable {
    let absolute: String?
    let relative: JSONPointer?
    /// A vocabulary can make a keyword an unknown one, which a schema that a reference leads
    /// directly to doesn't notice.
    let type: ObjectIdentifier

    init(_ location: KeywordContext.Location, type: ObjectIdentifier) {
      absolute = location.urlString
      relative = absolute == nil ? location.pointer : nil
      self.type = type
    }
  }

  private var sourceIndices: NumberTable<Int>
  private(set) var sources: [Source] = []

  private let paths: ContiguousArray<EvaluationLog.PathStep>
  /// The first path to the location of each path, once it has been looked up.
  private var firstPaths: [Int32?]
  /// The first path to each location, by its last step from the first path to the one before.
  private var firstPathsByStep: NumberTable<Int32>
  /// Where annotations are, by the numbers of their source and of the path to their location.
  private var positions: NumberTable<Int>

  private var lastResource: ObjectIdentifier?
  private var resources = NumberTable<Bool>()
  private var resourceURLs: Set<URL> = []
  /// The numbers of sources by their location, if several can have the same one.
  private var numbersByLocation: [KeywordLocation: Int]?

  init(paths: ContiguousArray<EvaluationLog.PathStep>, count: Int = 0) {
    self.paths = paths
    // Few logs have annotations from more keywords.
    sourceIndices = NumberTable(minimumCapacity: min(count, 48))
    sources.reserveCapacity(min(count, 48))
    firstPaths = Array(repeating: nil, count: paths.count)
    firstPathsByStep = NumberTable(minimumCapacity: paths.count)
    positions = NumberTable(minimumCapacity: count)
  }

  /// The position of a keyword in the list of sources, which it is added to if necessary.
  mutating func source(
    of keyword: any AnnotatingKeyword,
    at location: @autoclosure () -> KeywordContext.Location
  ) -> Int {
    if let known = sourceIndices[ObjectIdentifier(keyword)] { return known }
    let location = location()
    let type = ObjectIdentifier(Swift.type(of: keyword))
    let number = number(of: keyword, type: type, at: location)
    sourceIndices.set(sources.count, for: ObjectIdentifier(keyword))
    sources.append(Source(location: location, number: number, type: type))
    return sources.count - 1
  }

  /// The position of the first annotation from a source about a location, which is `position` if
  /// there wasn't any before.
  mutating func firstPosition(
    from source: Int,
    about path: Int32,
    orElse position: Int
  ) -> Int {
    let number = UInt64(sources[source].number)
    let key = number << 32 | UInt64(UInt32(bitPattern: firstPath(sameAs: path)))
    if let first = positions[key] { return first }
    positions.set(position, for: key)
    return position
  }

  private mutating func number(
    of keyword: any AnnotatingKeyword,
    type: ObjectIdentifier,
    at location: KeywordContext.Location
  ) -> Int {
    // A schema that was compiled more than once has several objects for the same keyword. They
    // belong to different resources with the same URL. Otherwise there is no need to compare
    // locations, which takes a lot longer.
    let resource = keyword.context.resource
    if ObjectIdentifier(resource) != lastResource {
      lastResource = ObjectIdentifier(resource)
      if resources[ObjectIdentifier(resource)] == nil {
        resources.set(true, for: ObjectIdentifier(resource))
        if !resourceURLs.insert(resource.url).inserted { compareLocations() }
      }
    }
    if location.urlString == nil { compareLocations() }
    guard numbersByLocation != nil else { return sources.count }

    let location = KeywordLocation(location, type: type)
    if let known = numbersByLocation?[location] { return known }
    numbersByLocation?[location] = sources.count
    return sources.count
  }

  private mutating func compareLocations() {
    guard numbersByLocation == nil else { return }
    numbersByLocation = Dictionary(
      sources.map { (KeywordLocation($0.location, type: $0.type), $0.number) },
      uniquingKeysWith: { first, _ in first }
    )
  }

  /// Identifies a location, which the log can have several paths to.
  private mutating func firstPath(sameAs path: Int32) -> Int32 {
    guard path != EvaluationLog.root else { return path }
    if let known = firstPaths[Int(path)] { return known }

    let step = paths[Int(path)]
    let parent = firstPath(sameAs: step.parent)
    let lastStep =
      UInt64(UInt32(bitPattern: parent)) << 32 | UInt64(UInt32(bitPattern: step.position))
    let first = firstPathsByStep[lastStep] ?? path
    if first == path { firstPathsByStep.set(path, for: lastStep) }
    firstPaths[Int(path)] = first
    return first
  }
}
