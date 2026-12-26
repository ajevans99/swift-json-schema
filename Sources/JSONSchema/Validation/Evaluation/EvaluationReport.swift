import Foundation
import OrderedCollections

/// Describes what an evaluation found out, from its log.
struct EvaluationReport: Sendable {
  /// Keeps the keywords that the log refers to alive.
  let schema: Schema
  /// The root of the instance and where it is, which the paths in the log start from.
  let instance: JSONValue
  let rootLocation: JSONPointer
  /// The part of the instance that the schema was applied to.
  let instanceLocation: JSONPointer
  let log: EvaluationLog

  var errors: [ValidationError]? {
    guard !log.failures.isEmpty else {
      // The result of a boolean schema always has a list.
      return schema.schema is BooleanSchema ? [] : nil
    }
    var locations = InstanceLocations(self)
    return errors(in: 0 ..< log.failures.count, at: &locations)
  }

  var annotations: [any AnyAnnotation]? {
    guard !log.annotations.isEmpty else { return nil }
    var locations = InstanceLocations(self)
    var container = AnnotationContainer(mayRepeat: log.mayRepeatAnnotations)
    for record in log.annotations {
      let (pointer, instance) = locations[record.path]
      container.insert(
        record.keyword.makeAnnotation(
          record.value,
          at: AnnotatedLocation(pointer: pointer, instance: instance, log: log)
        )
      )
    }
    return container.annotations
  }

  private func errors(
    in range: Range<Int>,
    at locations: inout InstanceLocations
  ) -> [ValidationError] {
    // Each failure comes right after its causes, so failures are found from last to first.
    var failures: [Int] = []
    var end = range.upperBound
    while end > range.lowerBound {
      failures.append(end - 1)
      end -= Int(log.failures[end - 1].count)
    }
    return failures.reversed()
      .map { index in
        let failure = log.failures[index]
        return failure.source.makeError(
          failure,
          at: locations[failure.path].pointer,
          causes: errors(in: index + 1 - Int(failure.count) ..< index, at: &locations)
        )
      }
  }
}

/// Finds the places in an instance that a log refers to.
struct InstanceLocations {
  typealias Location = (pointer: JSONPointer, instance: JSONValue)

  private let paths: ContiguousArray<EvaluationLog.PathStep>
  private let root: Location
  private var found: [Location?]

  init(_ report: EvaluationReport) {
    self.init(
      paths: report.log.paths,
      root: (report.rootLocation, report.instance)
    )
  }

  init(paths: ContiguousArray<EvaluationLog.PathStep>, root: Location) {
    self.paths = paths
    self.root = root
    found = Array(repeating: nil, count: paths.count)
  }

  subscript(path: Int32) -> Location {
    mutating get {
      guard path != EvaluationLog.root else { return root }
      if let location = found[Int(path)] { return location }
      let step = paths[Int(path)]
      let parent = self[step.parent]
      let location = Self.child(of: parent, at: Int(step.position))
      found[Int(path)] = location
      return location
    }
  }

  private static func child(of parent: Location, at position: Int) -> Location {
    switch parent.instance {
    case .object(let members) where position < 0:
      let name = members.keys[~position]
      return (parent.pointer.appending(.key(name)), .string(name.rawValue))
    case .object(let members):
      return (
        parent.pointer.appending(.key(members.keys[position])), members.values[position]
      )
    case .array(let elements):
      return (parent.pointer.appending(.index(position)), elements[position])
    default:
      preconditionFailure("Only objects and arrays contain other values")
    }
  }
}

/// The part of an instance that an annotation is about.
struct AnnotatedLocation {
  let pointer: JSONPointer
  let instance: JSONValue
  let log: EvaluationLog

  func positions(for value: EvaluationLog.Annotation.Value) -> [Int] {
    guard case .listed(let start, let count) = value else { return [] }
    let first = Int(start) - log.firstPosition
    return log.positions[first ..< first + Int(count)].map { Int($0) }
  }

  func memberNames(for value: EvaluationLog.Annotation.Value) -> OrderedSet<JSONKey> {
    guard case .object(let members) = instance else { return [] }
    if case .all = value { return members.keys }
    return OrderedSet(positions(for: value).map { members.keys[$0] })
  }
}
