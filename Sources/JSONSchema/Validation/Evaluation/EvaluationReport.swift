import Foundation
import OrderedCollections

/// Describes what an evaluation found out.
struct EvaluationReport: Sendable {
  /// The schema of the whole evaluation, which keeps everything that the log refers to alive.
  let root: Schema
  /// The schema that this is about, which is the root or was applied by it. As every result has a
  /// report, retaining both would make threads that share the schema wait for each other longer.
  private let unretainedSchema: Unmanaged<CompiledSchema>
  /// The schemas that the evaluation was in when it got to this one, outermost first, as far as
  /// they matter.
  let enclosingSchemas: [CompiledSchema]
  /// The root of the instance and where it is, which the paths in the log start from.
  let instance: JSONValue
  let rootLocation: JSONPointer
  /// The part of the instance that the schema was applied to.
  let instanceLocation: JSONPointer
  /// The version of the context's anchors that the evaluation knew.
  private let anchorVersion: Int
  /// The log of the evaluation. If it is missing, the instance has to be evaluated again.
  let log: EvaluationLog?

  var schema: CompiledSchema { unretainedSchema.takeUnretainedValue() }

  init(
    root: Schema,
    schema: CompiledSchema,
    enclosingSchemas: [CompiledSchema] = [],
    instance: JSONValue,
    rootLocation: JSONPointer,
    instanceLocation: JSONPointer,
    anchorVersion: Int = 0,
    log: EvaluationLog?
  ) {
    self.root = root
    self.unretainedSchema = Unmanaged.passUnretained(schema)
    self.enclosingSchemas = enclosingSchemas
    self.instance = instance
    self.rootLocation = rootLocation
    self.instanceLocation = instanceLocation
    self.anchorVersion = anchorVersion
    self.log = log
  }

  /// Calls `body` with the schema without retaining it.
  @inline(__always)
  func withSchema<Result>(_ body: (CompiledSchema) -> Result) -> Result {
    unretainedSchema._withUnsafeGuaranteedRef(body)
  }

  /// The report with a log.
  func recorded() -> EvaluationReport {
    guard log == nil else { return self }
    return EvaluationReport(
      root: root,
      schema: schema,
      enclosingSchemas: enclosingSchemas,
      instance: instance,
      rootLocation: rootLocation,
      instanceLocation: instanceLocation,
      log: root.record(
        instance,
        with: schema,
        inside: enclosingSchemas,
        anchorVersion: anchorVersion
      )
    )
  }

  var errors: [ValidationError]? {
    guard let log, !log.failures.isEmpty else { return nil }
    var locations = InstanceLocations(paths: log.paths, root: (rootLocation, instance))
    return errors(in: 0 ..< log.failures.count, of: log, through: nil, at: &locations)
  }

  var annotations: [any AnyAnnotation]? {
    guard let log, !log.annotations.isEmpty else { return nil }
    var locations = InstanceLocations(paths: log.paths, root: (rootLocation, instance))
    var container = AnnotationContainer(
      mayRepeat: log.mayRepeatAnnotations,
      capacity: log.annotations.count
    )
    for record in log.annotations {
      let (pointer, instance) = locations[record.path]
      container.insert(
        record.keyword.makeAnnotation(
          record.value,
          at: AnnotatedLocation(pointer: pointer, instance: instance, log: log)
        ),
        from: record.keyword,
        about: locations.firstPath(sameAs: record.path)
      )
    }
    return container.annotations
  }

  private func errors(
    in range: Range<Int>,
    of log: EvaluationLog,
    through reference: FollowedReference?,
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
        let location = locations[failure.path]
        let causes = index + 1 - Int(failure.count) ..< index
        return failure.source.makeError(failure, at: location, through: reference) {
          errors(in: causes, of: log, through: $0, at: &locations)
        }
      }
  }
}

/// Finds the places in an instance that a log refers to.
struct InstanceLocations {
  typealias Location = (pointer: JSONPointer, instance: JSONValue)

  private let paths: ContiguousArray<EvaluationLog.PathStep>
  private let root: Location
  private var found: [Location?]
  /// The first path to the location of each path, once it has been looked up.
  private var firstPaths: [Int32?] = []
  /// The first path to each location, by its last step from the first path to the one before.
  private var firstPathsByStep: [EvaluationLog.PathStep: Int32] = [:]

  init(paths: ContiguousArray<EvaluationLog.PathStep>, root: Location) {
    self.paths = paths
    self.root = root
    found = Array(repeating: nil, count: paths.count)
  }

  /// Identifies a location, which the log can have several paths to.
  mutating func firstPath(sameAs path: Int32) -> Int32 {
    guard path != EvaluationLog.root else { return path }
    if firstPaths.isEmpty { firstPaths = Array(repeating: nil, count: paths.count) }
    if let known = firstPaths[Int(path)] { return known }

    let step = paths[Int(path)]
    let lastStep = EvaluationLog.PathStep(
      parent: firstPath(sameAs: step.parent),
      position: step.position
    )
    let first = firstPathsByStep[lastStep] ?? path
    firstPathsByStep[lastStep] = first
    firstPaths[Int(path)] = first
    return first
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
