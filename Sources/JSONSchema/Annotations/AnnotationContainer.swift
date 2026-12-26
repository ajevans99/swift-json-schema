import Foundation

/// Collects the annotations of a result in the order they were made.
///
/// A schema that several references lead to can annotate the same location more than once. Its
/// annotations are reported once, in place of the first one.
///
/// Keywords are told apart by their objects, which have to outlive the container.
struct AnnotationContainer {
  /// Where a keyword is. Different pointers can lead to the same one, so its absolute location
  /// comes first.
  private struct KeywordLocation: Hashable {
    let absolute: String?
    let relative: JSONPointer?
    /// A vocabulary can make a keyword an unknown one, which a schema that a reference leads
    /// directly to doesn't notice.
    let type: ObjectIdentifier

    init(_ annotation: any AnyAnnotation) {
      absolute = annotation.absoluteSchemaLocation?.absoluteString
      relative = absolute == nil ? annotation.schemaLocation : nil
      type = ObjectIdentifier(Swift.type(of: annotation))
    }
  }

  private(set) var annotations: [any AnyAnnotation] = []
  private let mayRepeat: Bool
  /// Where annotations are, by the numbers of their keyword and of what they are about.
  private var positions: [UInt64: Int] = [:]
  private var keywordNumbers = IdentityTable<Int>()
  private var keywordCount = 0
  private var resources = IdentityTable<Bool>()
  private var resourceURLs: Set<URL> = []
  /// The numbers of keywords by their location, if there are several objects for the same one.
  private var numbersByLocation: [KeywordLocation: Int]?

  init(mayRepeat: Bool = true, capacity: Int = 0) {
    self.mayRepeat = mayRepeat
    annotations.reserveCapacity(capacity)
    if mayRepeat { positions.reserveCapacity(capacity) }
  }

  /// Adds an annotation that a keyword made about the part of the instance with some number.
  mutating func insert(
    _ annotation: any AnyAnnotation,
    from keyword: any AnnotatingKeyword,
    about instanceLocation: Int32
  ) {
    if mayRepeat {
      let number = number(of: keyword, annotation: annotation)
      let source = UInt64(number) << 32 | UInt64(UInt32(bitPattern: instanceLocation))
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

  private mutating func number(
    of keyword: any AnnotatingKeyword,
    annotation: any AnyAnnotation
  ) -> Int {
    if let known = keywordNumbers[ObjectIdentifier(keyword)] { return known }

    // A schema that was compiled more than once has several objects for the same keyword. They
    // belong to different resources with the same URL. Otherwise there is no need to compare
    // locations, which takes a lot longer.
    let resource = keyword.context.resource
    if resources[ObjectIdentifier(resource)] == nil {
      resources.set(true, for: ObjectIdentifier(resource))
      if !resourceURLs.insert(resource.url).inserted { compareLocations() }
    }
    if annotation.absoluteSchemaLocation == nil { compareLocations() }

    var number = keywordCount
    if numbersByLocation != nil {
      let location = KeywordLocation(annotation)
      number = numbersByLocation?[location] ?? number
      numbersByLocation?[location] = number
    }
    if number == keywordCount { keywordCount += 1 }
    keywordNumbers.set(number, for: ObjectIdentifier(keyword))
    return number
  }

  private mutating func compareLocations() {
    guard numbersByLocation == nil else { return }
    numbersByLocation = Dictionary(
      positions.map { (KeywordLocation(annotations[$0.value]), Int($0.key >> 32)) },
      uniquingKeysWith: { first, _ in first }
    )
  }
}
