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

  /// The locations of the instance that paths in the log lead to.
  func instanceLocations(in log: EvaluationLog) -> InstanceLocations<JSONPointer> {
    InstanceLocations(paths: log.paths, root: (rootLocation, instance))
  }

  var errors: [ValidationError]? {
    guard let log, !log.failures.isEmpty else { return nil }
    var locations = instanceLocations(in: log)
    return errors(in: 0 ..< log.failures.count, of: log, through: nil, at: &locations)
  }

  private func errors(
    in range: Range<Int>,
    of log: EvaluationLog,
    through reference: FollowedReference?,
    at locations: inout InstanceLocations<JSONPointer>
  ) -> [ValidationError] {
    log.lastFailures(in: range)
      .map { index in
        let failure = log.failures[index]
        let source = failure.source.errorLocation(for: failure.reason)
        let keywordLocation = reference.location(of: source.pointer)
        let lastReference =
          failure.target.map {
            FollowedReference(
              location: keywordLocation,
              target: $0.takeUnretainedValue().location
            )
          } ?? reference

        let (instanceLocation, instance) = locations[failure.path]
        let contents = failure.source.describe(
          failure.reason,
          of: instance,
          causes: errors(in: log.causes(of: index), of: log, through: lastReference, at: &locations)
        )
        return ValidationError(
          keyword: failure.source.errorKeyword,
          message: contents.message,
          keywordLocation: keywordLocation,
          absoluteKeywordLocation: source.url,
          instanceLocation: instanceLocation,
          errors: contents.errors
        )
      }
  }

  var annotations: [any AnyAnnotation]? {
    guard let log, !log.annotations.isEmpty else { return nil }
    var locations = instanceLocations(in: log)
    let repeated = RepeatedAnnotations(in: log, of: self)
    return log.annotations(except: repeated) { position, annotation in
      repeated.merged[position] ?? log.makeAnnotation(annotation, at: &locations)
    }
  }
}

extension EvaluationLog {
  /// The last failure of each group in a range, where the failures that caused another one come
  /// right before it.
  func lastFailures(in range: Range<Int>) -> [Int] {
    var failures: [Int] = []
    var end = range.upperBound
    while end > range.lowerBound {
      failures.append(end - 1)
      end -= Int(self.failures[end - 1].count)
    }
    failures.reverse()
    return failures
  }

  /// The range of the failures that caused another one.
  func causes(of failure: Int) -> Range<Int> {
    failure + 1 - Int(failures[failure].count) ..< failure
  }

  func makeAnnotation(
    _ annotation: Annotation,
    at locations: inout InstanceLocations<JSONPointer>
  ) -> any AnyAnnotation {
    let (location, instance) = locations[annotation.path]
    return annotation.keyword.makeAnnotation(
      annotation.value,
      of: instance,
      at: location,
      in: self
    )
  }

  /// Transforms the annotations, along with their positions, that aren't repeated.
  func annotations<Element>(
    except repeated: RepeatedAnnotations,
    _ transform: (Int, Annotation) -> Element
  ) -> [Element] {
    var elements: [Element] = []
    elements.reserveCapacity(annotations.count - repeated.positions.count)
    var repetitions = repeated.positions.makeIterator()
    var next = repetitions.next()
    for (position, annotation) in annotations.enumerated() {
      if position == next {
        next = repetitions.next()
      } else {
        elements.append(transform(position, annotation))
      }
    }
    return elements
  }
}

/// How evaluations got to a schema. Errors in it say that they are inside of the reference.
struct FollowedReference {
  /// Where the reference is, seen from the root of the first document.
  let location: JSONPointer
  /// Where the schema that it leads to is in its own document.
  let target: JSONPointer
}

extension FollowedReference? {
  /// The location of a keyword in the target of the reference, if there is one.
  func location(of pointer: JSONPointer) -> JSONPointer {
    guard let self else { return pointer }
    return self.location.appending(pointer: pointer, relativeTo: self.target)
  }
}

/// A way to say where something is in an instance.
protocol LocationName {
  func appending(_ component: JSONPointer.Component) -> Self
}

extension JSONPointer: LocationName {}

/// Finds the places in an instance that a log refers to.
struct InstanceLocations<Name: LocationName> {
  typealias Location = (name: Name, instance: JSONValue)

  private let paths: ContiguousArray<EvaluationLog.PathStep>
  private let root: Location
  private var found: [Location?]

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
      return (parent.name.appending(.key(name)), .string(name.rawValue))
    case .object(let members):
      return (parent.name.appending(.key(members.keys[position])), members.values[position])
    case .array(let elements):
      return (parent.name.appending(.index(position)), elements[position])
    default:
      preconditionFailure("Only objects and arrays contain other values")
    }
  }
}
