import Foundation

public struct ValidationResult: Sendable, Encodable, Equatable {
  public let isValid: Bool
  public let keywordLocation: JSONPointer
  public let instanceLocation: JSONPointer
  private let details: Details

  public var absoluteKeywordLocation: URL? { details.absoluteKeywordLocation }
  public var errors: [ValidationError]? { details.errors }
  /// Operational failures that prevented evaluation, rather than ordinary constraint mismatches.
  ///
  /// Examples are arithmetic that exceeds a resource limit and a `$ref` that leads back to itself
  /// without moving into the instance.
  public var evaluationErrors: [ValidationError]? { details.evaluationErrors }
  public var annotations: [AnyAnnotation]? { details.annotations }

  /// Incomplete evaluations always have `isValid == false` and cannot be negated into a match.
  public var isEvaluationComplete: Bool { details.isEvaluationComplete }

  init(
    valid: Bool,
    keywordLocation: JSONPointer,
    absoluteKeywordLocation: URL? = nil,
    instanceLocation: JSONPointer,
    errors: [ValidationError]? = nil,
    evaluationErrors: [ValidationError]? = nil,
    annotations: [AnyAnnotation]? = nil
  ) {
    self.isValid = valid && (evaluationErrors?.isEmpty ?? true)
    self.keywordLocation = keywordLocation
    self.instanceLocation = instanceLocation
    self.details = .given(
      GivenDetails(
        absoluteKeywordLocation: absoluteKeywordLocation,
        errors: errors,
        evaluationErrors: evaluationErrors,
        annotations: annotations
      )
    )
  }

  /// Creates a result that describes the outcome when someone asks for more than that. If it is
  /// already certain that nothing kept the evaluation from having an outcome, `isComplete` says so.
  init(
    _ report: consuming EvaluationReport,
    outcome: Evaluation.Outcome,
    isComplete: Bool? = nil
  ) {
    self.isValid = outcome == .valid
    self.keywordLocation = report.withSchema { $0.location }
    self.instanceLocation = report.instanceLocation
    self.details = .reported(ReportedDetails(report, outcome: outcome, isComplete: isComplete))
  }

  private struct GivenDetails: Sendable {
    let absoluteKeywordLocation: URL?
    let errors: [ValidationError]?
    let evaluationErrors: [ValidationError]?
    let annotations: [AnyAnnotation]?
  }

  private enum Details: Sendable {
    indirect case given(GivenDetails)
    case reported(ReportedDetails)

    var absoluteKeywordLocation: URL? {
      switch self {
      case .given(let details): details.absoluteKeywordLocation
      case .reported(let details): details.absoluteKeywordLocation
      }
    }

    var errors: [ValidationError]? {
      switch self {
      case .given(let details): details.errors
      case .reported(let details): details.errors
      }
    }

    var evaluationErrors: [ValidationError]? {
      switch self {
      case .given(let details): details.evaluationErrors
      // Evaluation stops at the first failure to evaluate, so that is the last error.
      case .reported(let details):
        details.isComplete ? nil : details.errors.map { Array($0.suffix(1)) }
      }
    }

    var annotations: [AnyAnnotation]? {
      switch self {
      case .given(let details): details.annotations
      case .reported(let details): details.annotations
      }
    }

    var isEvaluationComplete: Bool {
      switch self {
      case .given(let details): details.evaluationErrors?.isEmpty ?? true
      case .reported(let details): details.isComplete
      }
    }
  }

  enum CodingKeys: String, CodingKey {
    case isValid = "valid"
    case keywordLocation
    case absoluteKeywordLocation
    case instanceLocation
    case errors
    case evaluationErrors
    case annotations
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(isValid, forKey: .isValid)
    try container.encode(keywordLocation, forKey: .keywordLocation)
    try container.encodeIfPresent(absoluteKeywordLocation, forKey: .absoluteKeywordLocation)
    try container.encode(instanceLocation, forKey: .instanceLocation)
    try container.encodeIfPresent(errors, forKey: .errors)
    try container.encodeIfPresent(evaluationErrors, forKey: .evaluationErrors)
    try container.encodeIfPresent(
      annotations?.map { AnyAnnotationWrapper(annotation: $0) },
      forKey: .annotations
    )
  }

  public static func == (lhs: ValidationResult, rhs: ValidationResult) -> Bool {
    lhs.isValid == rhs.isValid
      && lhs.keywordLocation == rhs.keywordLocation
      && lhs.absoluteKeywordLocation == rhs.absoluteKeywordLocation
      && lhs.instanceLocation == rhs.instanceLocation
      && lhs.errors == rhs.errors
      && lhs.evaluationErrors == rhs.evaluationErrors
  }
}

/// The parts of a result that are only worked out when they are first used.
///
/// Callers often only need to know whether the instance is valid, and describing every error and
/// annotation takes longer than the evaluation itself.
private struct ReportedDetails: Sendable {
  private struct State: Sendable {
    var report: EvaluationReport
    var isComplete: Bool?
    var errors: [ValidationError]??
    var annotations: [AnyAnnotation]??
  }

  private let state: LockIsolated<State>

  init(
    _ report: consuming EvaluationReport,
    outcome: Evaluation.Outcome,
    isComplete: Bool?
  ) {
    // If the instance is valid, there is no need to look for errors. But the result of a boolean
    // schema always has a list.
    let errors: [ValidationError]?? =
      outcome == .valid ? .some(report.withSchema { $0.isBoolean } ? [] : nil) : .none
    // An evaluation that stopped at a failure may have missed that the outcome is unknown.
    let isComplete: Bool? =
      switch outcome {
      case .valid: true
      case .invalid:
        report.withSchema { report.root.hasCertainOutcome(with: $0) }
          ? true : isComplete ?? report.log?.isComplete
      case .incomplete: false
      }
    state = LockIsolated(State(report: report, isComplete: isComplete, errors: errors))
  }

  var absoluteKeywordLocation: URL? {
    state.read { $0.report.schema }.absoluteLocation
  }

  var isComplete: Bool {
    if let known = state.read({ $0.isComplete }) { return known }
    let isComplete = recordedReport.log?.isComplete ?? true
    state.withLock { $0.isComplete = isComplete }
    return isComplete
  }

  // Everything is worked out outside the lock. What is stored first wins.

  var errors: [ValidationError]? {
    if let known = state.read({ $0.errors }) { return known }
    let report = recordedReport
    let errors = withExtendedLifetime(report) { report.errors }
    return state.withLock { state in
      if let known = state.errors { return known }
      state.errors = .some(errors)
      return errors
    }
  }

  var annotations: [AnyAnnotation]? {
    if let known = state.read({ $0.annotations }) { return known }
    let report = recordedReport
    let annotations = withExtendedLifetime(report) { report.annotations }
    return state.withLock { state in
      if let known = state.annotations { return known }
      state.annotations = .some(annotations)
      return annotations
    }
  }

  private var recordedReport: EvaluationReport {
    let report = state.read { $0.report }
    guard report.log == nil else { return report }
    let recorded = report.recorded()
    return state.withLock { state in
      if state.report.log == nil { state.report = recorded }
      return state.report
    }
  }
}

// Present the parts of the result, not how they are stored.
extension ValidationResult: CustomReflectable {
  public var customMirror: Mirror {
    Mirror(
      self,
      children: [
        "isValid": isValid,
        "keywordLocation": keywordLocation,
        "absoluteKeywordLocation": absoluteKeywordLocation as Any,
        "instanceLocation": instanceLocation,
        "errors": errors as Any,
        "evaluationErrors": evaluationErrors as Any,
        "annotations": annotations as Any,
      ],
      displayStyle: .struct
    )
  }
}

public struct ValidationError: Sendable, Codable, Equatable {
  public let keyword: String
  public let message: String
  public let keywordLocation: JSONPointer
  public let absoluteKeywordLocation: URL?
  public let instanceLocation: JSONPointer
  public let errors: [ValidationError]?  // For nested errors

  init(
    keyword: String,
    message: String,
    keywordLocation: JSONPointer,
    absoluteKeywordLocation: URL? = nil,
    instanceLocation: JSONPointer,
    errors: [ValidationError]? = nil
  ) {
    self.keyword = keyword
    self.message = message
    self.keywordLocation = keywordLocation
    self.absoluteKeywordLocation = absoluteKeywordLocation
    self.instanceLocation = instanceLocation
    self.errors = errors
  }
}

public struct AnyAnnotationWrapper: Sendable, Encodable {
  let annotation: AnyAnnotation

  enum CodingKeys: String, CodingKey {
    case keywordLocation
    case absoluteKeywordLocation
    case instanceLocation
    case annotation
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(annotation.schemaLocation, forKey: .keywordLocation)
    try container.encodeIfPresent(
      annotation.absoluteSchemaLocation,
      forKey: .absoluteKeywordLocation
    )
    try container.encode(annotation.instanceLocation, forKey: .instanceLocation)
    try container.encode(annotation.jsonValue, forKey: .annotation)
  }
}

extension ValidationError {
  /// Returns a copy of the error whose `keywordLocation` is rewritten so it appears
  /// underneath a referencing keyword (for example `$ref`).
  ///
  /// - Parameters:
  ///   - prefix: The pointer belonging to the referencing keyword that should prefix the error.
  ///   - base: The pointer at which the referenced schema begins; segments before this base are removed.
  /// - Returns: A cloned `ValidationError` whose `keywordLocation` (and any nested child errors)
  ///   are rebased beneath the referencing keyword while preserving absolute locations.
  func prefixedKeywordLocation(
    with prefix: JSONPointer,
    removingBase base: JSONPointer
  ) -> ValidationError {
    let relativePointer = keywordLocation.relative(toBase: base)
    let newKeywordLocation = prefix.appending(pointer: relativePointer)
    let prefixedChildren = errors?
      .map {
        $0.prefixedKeywordLocation(with: prefix, removingBase: base)
      }

    return ValidationError(
      keyword: keyword,
      message: message,
      keywordLocation: newKeywordLocation,
      absoluteKeywordLocation: absoluteKeywordLocation,
      instanceLocation: instanceLocation,
      errors: prefixedChildren
    )
  }
}
