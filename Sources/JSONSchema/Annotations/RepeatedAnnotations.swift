import Foundation

/// The annotations in a log that repeat an earlier one.
///
/// A schema that several references lead to can annotate the same location more than once. Its
/// annotations are reported once, in place of the first one.
struct RepeatedAnnotations {
  /// The positions of the annotations to leave out, in ascending order.
  private(set) var positions: [Int] = []
  /// What to report instead of an annotation that was repeated with other values, by its position.
  private(set) var merged: [Int: any AnyAnnotation] = [:]

  init(in log: EvaluationLog, of report: EvaluationReport) {
    guard log.mayRepeatAnnotations else { return }
    var index = AnnotationIndex(paths: log.paths, minimumCapacity: log.annotations.count)
    var locations = report.instanceLocations(in: log)
    for (position, annotation) in log.annotations.enumerated() {
      let first = index.firstPosition(
        of: annotation.keyword,
        at: annotation.keyword.annotationLocation,
        about: annotation.path,
        orElse: position
      )
      guard first < position else { continue }
      positions.append(position)

      let earlier = log.annotations[first]
      if merged[first] == nil, earlier.isCertainlyEqual(to: annotation) { continue }
      let existing = merged[first] ?? log.makeAnnotation(earlier, at: &locations)
      let repetition = log.makeAnnotation(annotation, at: &locations)
      if existing.jsonValue != repetition.jsonValue,
        let result = existing.merged(with: repetition)
      {
        merged[first] = result
      }
    }
  }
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
  /// Where a keyword is. Different pointers can lead to the same one, so its absolute location
  /// comes first.
  private struct KeywordLocation: Hashable {
    let absolute: String?
    let relative: JSONPointer?
    /// A vocabulary can make a keyword an unknown one, which a schema that a reference leads
    /// directly to doesn't notice.
    let type: ObjectIdentifier

    init(_ location: KeywordContext.Location, of keyword: any AnnotatingKeyword) {
      absolute = location.urlString
      relative = absolute == nil ? location.pointer : nil
      type = ObjectIdentifier(Swift.type(of: keyword))
    }
  }

  private let paths: ContiguousArray<EvaluationLog.PathStep>
  /// The first path to the location of each path, once it has been looked up.
  private var firstPaths: [Int32?]
  /// The first path to each location, by its last step from the first path to the one before.
  private var firstPathsByStep: NumberTable<Int32>

  /// Where annotations are, by the numbers of their keyword and of the path to their location.
  private var positions: NumberTable<Int>
  private var keywordNumbers: NumberTable<Int>
  /// The first keyword with each number.
  private var keywords: [(keyword: any AnnotatingKeyword, location: KeywordContext.Location)] = []
  private var lastResource: SchemaResource?
  private var resources = NumberTable<Bool>()
  private var resourceURLs: Set<URL> = []
  /// The numbers of keywords by their location, if there are several objects for the same one.
  private var numbersByLocation: [KeywordLocation: Int]?

  init(paths: ContiguousArray<EvaluationLog.PathStep>, minimumCapacity: Int = 0) {
    self.paths = paths
    firstPaths = Array(repeating: nil, count: paths.count)
    firstPathsByStep = NumberTable(minimumCapacity: paths.count)
    positions = NumberTable(minimumCapacity: minimumCapacity)
    keywordNumbers = NumberTable(minimumCapacity: min(minimumCapacity, 32))
  }

  /// The position of the first annotation from a keyword about a location, which is `position` if
  /// there wasn't any before.
  mutating func firstPosition(
    of keyword: any AnnotatingKeyword,
    at location: @autoclosure () -> KeywordContext.Location,
    about path: Int32,
    orElse position: Int
  ) -> Int {
    let number = keywordNumbers[ObjectIdentifier(keyword)] ?? add(keyword, at: location())
    let source = UInt64(number) << 32 | UInt64(UInt32(bitPattern: firstPath(sameAs: path)))
    if let first = positions[source] { return first }
    positions.set(position, for: source)
    return position
  }

  private mutating func add(
    _ keyword: any AnnotatingKeyword,
    at location: KeywordContext.Location
  ) -> Int {
    // A schema that was compiled more than once has several objects for the same keyword. They
    // belong to different resources with the same URL. Otherwise there is no need to compare
    // locations, which takes a lot longer.
    let resource = keyword.context.resource
    if resource !== lastResource {
      lastResource = resource
      if resources[ObjectIdentifier(resource)] == nil {
        resources.set(true, for: ObjectIdentifier(resource))
        if !resourceURLs.insert(resource.url).inserted { compareLocations() }
      }
    }
    if location.urlString == nil { compareLocations() }

    var number = keywords.count
    if numbersByLocation != nil {
      let location = KeywordLocation(location, of: keyword)
      number = numbersByLocation?[location] ?? number
      numbersByLocation?[location] = number
    }
    if number == keywords.count { keywords.append((keyword, location)) }
    keywordNumbers.set(number, for: ObjectIdentifier(keyword))
    return number
  }

  private mutating func compareLocations() {
    guard numbersByLocation == nil else { return }
    numbersByLocation = Dictionary(
      keywords.enumerated()
        .map { (KeywordLocation($0.element.location, of: $0.element.keyword), $0.offset) },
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
