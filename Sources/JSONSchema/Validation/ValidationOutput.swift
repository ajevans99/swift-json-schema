import Foundation
import OrderedCollections

public enum ValidationOutputLevel: Hashable, Sendable {
  case flag
  case basic
  case detailed
  case verbose
}

public struct ValidationOutputConfiguration: Sendable, Equatable {
  public var level: ValidationOutputLevel

  public init(level: ValidationOutputLevel) {
    self.level = level
  }

  /// Convenience for producing the spec's "flag" level output, which is a boolean result.
  public static let flag = ValidationOutputConfiguration(level: .flag)

  /// Convenience for producing the spec's "basic" level output, which is a single result object.
  public static let basic = ValidationOutputConfiguration(level: .basic)

  /// Convenience for producing the spec's "detailed" level output, which condenses the validation tree.
  public static let detailed = ValidationOutputConfiguration(level: .detailed)

  /// Convenience for producing the spec's "verbose" level output, which preserves the full validation tree.
  public static let verbose = ValidationOutputConfiguration(level: .verbose)
}

extension ValidationResult {
  public func renderedOutput(level: ValidationOutputLevel) throws -> JSONValue {
    guard level != .flag else { return .boolean(isValid) }
    if let report = recordedReport, let log = report.log {
      var renderer = OutputRenderer(LoggedFindings(report, log: log))
      return renderer.render(self, level: level)
    }
    var renderer = OutputRenderer(ListedFindings(result: self))
    return renderer.render(self, level: level)
  }

  public func renderedOutput(configuration: ValidationOutputConfiguration) throws -> JSONValue {
    try renderedOutput(level: configuration.level)
  }

  /// The annotations as JSON, with members that match ``AnyAnnotationWrapper/encode(to:)``.
  var annotationsJSONValue: JSONValue? {
    guard let report = recordedReport, let log = report.log else {
      return ListedFindings(result: self).annotations().map { .array($0) }
    }
    var findings = LoggedFindings(report, log: log)
    return findings.annotations().map { .array($0) }
  }
}

/// The errors and annotations of a result, as far as output formats show them.
///
/// Not copyable, so that what it remembers about locations is never copied either.
private protocol Findings: ~Copyable {
  associatedtype Failure

  var failures: [Failure] { get }
  /// The failures that caused another one. Only errors without a cause have a message.
  func causes(of failure: Failure) -> [Failure]
  mutating func message(for failure: Failure) -> String
  mutating func location(of failure: Failure) -> OutputLocation

  mutating func annotations() -> [JSONValue]?
}

/// Where a keyword found out something about an instance.
private struct OutputLocation {
  let keyword: String
  let absoluteKeyword: String?
  let instance: String
}

/// Makes the objects for errors or annotations. Each shares the names of its members with the ones
/// before it, unless it has other ones.
private struct OutputObjects {
  /// The name of the member that comes after the location.
  private let contentName: JSONKey
  private let isError: Bool
  /// The first object with the same members, or one with a place for each value once there are more.
  private var template: JSONValue.Object?
  private var isFirst = true

  init(errorsWith contentName: JSONKey) {
    self.contentName = contentName
    self.isError = true
  }

  init(annotationsWith contentName: JSONKey) {
    self.contentName = contentName
    self.isError = false
  }

  mutating func make(
    keyword: String,
    absoluteKeyword: String?,
    instance: String,
    _ content: consuming JSONValue
  ) -> JSONValue {
    let count = (isError ? 4 : 3) + (absoluteKeyword == nil ? 0 : 1)
    guard var object = template, object.count == count else {
      var object = JSONValue.Object(minimumCapacity: count)
      if isError { object["valid"] = false }
      object["keywordLocation"] = .string(keyword)
      if let absoluteKeyword { object["absoluteKeywordLocation"] = .string(absoluteKeyword) }
      object["instanceLocation"] = .string(instance)
      object[contentName] = content
      template = object
      isFirst = true
      return .object(object)
    }

    if isFirst {
      object = object.mapValues { _ in .null }
      template = object
      isFirst = false
    }
    var next = 0
    if isError {
      object.values[next] = false
      next += 1
    }
    object.values[next] = .string(keyword)
    next += 1
    if let absoluteKeyword {
      object.values[next] = .string(absoluteKeyword)
      next += 1
    }
    object.values[next] = .string(instance)
    object.values[next + 1] = content
    return .object(object)
  }
}

/// Renders a result in the output formats of the specification.
private struct OutputRenderer<Source: Findings & ~Copyable>: ~Copyable {
  private var findings: Source
  private var leaves = OutputObjects(errorsWith: "error")
  private var branches = OutputObjects(errorsWith: "errors")

  init(_ findings: consuming Source) { self.findings = findings }

  mutating func render(_ result: ValidationResult, level: ValidationOutputLevel) -> JSONValue {
    var errors: [JSONValue] = []
    for failure in findings.failures {
      if level == .basic {
        appendErrorsWithoutCause(from: failure, to: &errors)
      } else {
        errors.append(error(failure, isCondensed: level == .detailed))
      }
    }

    var object = JSONValue.Object(minimumCapacity: 6)
    object["valid"] = .boolean(result.isValid)
    object["keywordLocation"] = .string(result.keywordLocation.jsonPointerString)
    if let url = result.absoluteKeywordLocation {
      object["absoluteKeywordLocation"] = .string(url.absoluteString)
    }
    object["instanceLocation"] = .string(result.instanceLocation.jsonPointerString)
    if !errors.isEmpty {
      object["errors"] = .array(errors)
    } else if !result.isValid {
      object["error"] = "Validation failed."
    }
    if result.isValid, let annotations = findings.annotations(), !annotations.isEmpty {
      object["annotations"] = .array(annotations)
    }
    return .object(object)
  }

  private mutating func appendErrorsWithoutCause(
    from failure: Source.Failure,
    to errors: inout [JSONValue]
  ) {
    let causes = findings.causes(of: failure)
    guard !causes.isEmpty else { return errors.append(error(failure, isCondensed: true)) }
    for cause in causes { appendErrorsWithoutCause(from: cause, to: &errors) }
  }

  /// An error with everything that caused it. The condensed form leaves out errors that only have a
  /// single cause.
  private mutating func error(_ failure: Source.Failure, isCondensed: Bool) -> JSONValue {
    let causes = findings.causes(of: failure)
    if isCondensed, causes.count == 1 { return error(causes[0], isCondensed: true) }

    let location = findings.location(of: failure)
    guard !causes.isEmpty else {
      return leaves.make(
        keyword: location.keyword,
        absoluteKeyword: location.absoluteKeyword,
        instance: location.instance,
        .string(findings.message(for: failure))
      )
    }
    var errors: [JSONValue] = []
    errors.reserveCapacity(causes.count)
    for cause in causes { errors.append(error(cause, isCondensed: isCondensed)) }
    return branches.make(
      keyword: location.keyword,
      absoluteKeyword: location.absoluteKeyword,
      instance: location.instance,
      .array(errors)
    )
  }
}

/// The findings in a log. Reading them there takes much less time than making the errors and
/// annotations, because most parts of those don't appear in the output.
private struct LoggedFindings: Findings, ~Copyable {
  /// A failure in the log, and the reference to the schema that it belongs to.
  struct Failure {
    let index: Int
    let reference: Reference?
  }

  /// How the evaluation got to a schema. Errors in it say that they are inside of the reference.
  struct Reference {
    let location: String
    let target: KeywordContext.Location
  }

  private let report: EvaluationReport
  private let log: EvaluationLog
  private var locations: InstanceLocations<String>

  init(_ report: EvaluationReport, log: EvaluationLog) {
    self.report = report
    self.log = log
    locations = InstanceLocations(
      paths: log.paths,
      root: (report.rootLocation.jsonPointerString, report.instance)
    )
  }

  var failures: [Failure] {
    log.lastFailures(in: log.failures.indices).map { Failure(index: $0, reference: nil) }
  }

  func causes(of failure: Failure) -> [Failure] {
    let causes = log.causes(of: failure.index)
    guard !causes.isEmpty else { return [] }
    let reference =
      log.failures[failure.index].target
      .map {
        Reference(
          location: keywordLocation(of: failure).name,
          target: $0.takeUnretainedValue().resolvedLocation
        )
      } ?? failure.reference
    return log.lastFailures(in: causes).map { Failure(index: $0, reference: reference) }
  }

  mutating func message(for failure: Failure) -> String {
    let record = log.failures[failure.index]
    let instance = locations[record.path].instance
    return record.source.describe(record.reason, of: instance, causes: []).message
  }

  mutating func location(of failure: Failure) -> OutputLocation {
    let (keyword, source) = keywordLocation(of: failure)
    return OutputLocation(
      keyword: keyword,
      absoluteKeyword: source.urlString,
      instance: locations[log.failures[failure.index].path].name
    )
  }

  private func keywordLocation(
    of failure: Failure
  ) -> (name: String, source: KeywordContext.Location) {
    let record = log.failures[failure.index]
    let source = record.source.errorLocation(for: record.reason)
    guard let reference = failure.reference else { return (source.pointerString, source) }
    let isInside = source.pointer.path.starts(with: reference.target.pointer.path)
    let rest = source.pointerString.utf8
      .dropFirst(isInside ? reference.target.pointerString.utf8.count : 0)
    return (reference.location + Substring(rest), source)
  }

  mutating func annotations() -> [JSONValue]? {
    guard !log.annotations.isEmpty else { return nil }
    var objects = OutputObjects(annotationsWith: "annotation")
    return report.mapAnnotations(of: log) { annotation in
      let (name, instance) = locations[annotation.path]
      return objects.make(
        keyword: annotation.location.pointerString,
        absoluteKeyword: annotation.location.urlString,
        instance: name,
        annotation.keyword.jsonValue(annotation.value, of: instance, in: log)
      )
    } replace: {
      guard case .object(var object) = $0 else { return }
      object["annotation"] = $1.jsonValue
      $0 = .object(object)
    }
  }
}

extension String: LocationName {
  /// Adds a component to the string of a pointer.
  func appending(_ component: JSONPointer.Component) -> String {
    let token = component.encodedFragment
    var string = ""
    string.reserveCapacity(utf8.count + 1 + token.utf8.count)
    string += self
    string += "/"
    string += token
    return string
  }
}

/// The findings of a result that lists them itself.
private struct ListedFindings: Findings {
  let result: ValidationResult

  var failures: [ValidationError] { result.errors ?? [] }

  func causes(of error: ValidationError) -> [ValidationError] { error.errors ?? [] }

  func message(for error: ValidationError) -> String { error.message }

  func location(of error: ValidationError) -> OutputLocation {
    OutputLocation(
      keyword: error.keywordLocation.jsonPointerString,
      absoluteKeyword: error.absoluteKeywordLocation?.absoluteString,
      instance: error.instanceLocation.jsonPointerString
    )
  }

  func annotations() -> [JSONValue]? {
    var objects = OutputObjects(annotationsWith: "annotation")
    return result.annotations?
      .map {
        objects.make(
          keyword: $0.schemaLocation.jsonPointerString,
          absoluteKeyword: $0.absoluteSchemaLocation?.absoluteString,
          instance: $0.instanceLocation.jsonPointerString,
          $0.jsonValue
        )
      }
  }
}
