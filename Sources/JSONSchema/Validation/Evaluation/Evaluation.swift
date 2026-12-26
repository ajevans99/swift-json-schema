/// One evaluation of a schema, and of everything it refers to, against one instance.
///
/// Keywords receive the evaluation explicitly and leave their findings in its log. Everything
/// that depends on the path taken so far, such as the current location and the dynamic scope, is
/// here too, so evaluations never affect each other: not from different threads, nor when a
/// format validator starts another one.
package struct Evaluation: ~Copyable {
  package enum Outcome {
    case valid
    case invalid
    /// The schema couldn't be evaluated, so whether the instance is valid is unknown.
    case incomplete
  }

  /// Which annotations of a subschema become annotations of the schema around it.
  enum AnnotationPolicy {
    case always
    case ifValid
    case never
  }

  /// The member or element of the enclosing location that is being evaluated.
  private struct Location {
    let position: Int32
    /// Its index in the log's paths, once a record needed it.
    var path: Int32?
    /// The most recent annotation of the location, or -1.
    var lastAnnotation: Int32 = -1
  }

  private(set) var log = EvaluationLog()
  private var location = Location(position: 0, path: EvaluationLog.root)
  private var enclosingLocations: ContiguousArray<Location> = []

  /// The dynamic scope, outermost first.
  var dynamicScope = DynamicScope()
  /// Where references lead, including the ones that earlier evaluations have followed.
  var resolvedReferences = ResolvedReferences()
  /// Where references lead that depend on the dynamic scope.
  var resolvedDynamicReferences = ResolvedReferences()
  /// The references that led here, outermost first.
  private var activeReferences: ContiguousArray<ActiveReference> = []

  /// The evaluations of subschemas so far, for each evaluation in progress. Empty unless they are
  /// being recorded.
  private var recordings: ContiguousArray<[RecordedEvaluation]> = []

  // MARK: - Subschemas

  /// Applies a subschema to the instance that its parent is being applied to.
  mutating func apply(
    _ schema: CompiledSchema,
    to instance: JSONValue,
    keepingAnnotations policy: AnnotationPolicy = .ifValid,
    reference: String? = nil
  ) -> Outcome {
    let annotationCount = log.annotations.count
    let positionCount = log.positions.count
    let lastAnnotation = location.lastAnnotation

    let outcome =
      recordings.isEmpty
      ? schema.evaluate(instance, in: &self)
      : record(schema, instance: instance, reference: reference)

    if log.annotations.count > annotationCount {
      let keep: Bool
      switch policy {
      case .always: keep = outcome != .incomplete
      case .ifValid: keep = outcome == .valid
      case .never: keep = false
      }
      if !keep {
        log.annotations.removeLast(log.annotations.count - annotationCount)
        log.positions.removeLast(log.positions.count - positionCount)
        location.lastAnnotation = lastAnnotation
      }
    }
    return outcome
  }

  /// Applies a subschema to a member or element of the instance that its parent is being
  /// applied to.
  mutating func apply(
    _ schema: CompiledSchema,
    to child: JSONValue,
    at position: Int,
    keepingAnnotations policy: AnnotationPolicy = .ifValid
  ) -> Outcome {
    enclosingLocations.append(location)
    location = Location(position: Int32(truncatingIfNeeded: position), path: nil)
    let outcome = apply(schema, to: child, keepingAnnotations: policy)
    location = enclosingLocations.removeLast()
    return outcome
  }

  /// Applies a subschema to the name of a member. The result is located at the member.
  mutating func apply(
    _ schema: CompiledSchema,
    toName name: JSONKey,
    at position: Int
  ) -> Outcome {
    apply(schema, to: .string(name.rawValue), at: ~position, keepingAnnotations: .never)
  }

  // MARK: - Annotations

  var annotationCount: Int { log.annotations.count }

  mutating func annotate(
    _ keyword: any AnnotatingKeyword,
    _ value: EvaluationLog.Annotation.Value = .keywordValue,
    as role: EvaluationLog.Annotation.Role = .other
  ) {
    let annotation = EvaluationLog.Annotation(
      keyword: keyword,
      value: value,
      role: role,
      path: currentPath(),
      previous: location.lastAnnotation
    )
    location.lastAnnotation = Int32(truncatingIfNeeded: log.annotations.count)
    log.annotations.append(annotation)
  }

  /// Annotates the instance with the positions of some of its `total` members or elements.
  mutating func annotate(
    _ keyword: any AnnotatingKeyword,
    positions: PositionSet,
    count: Int,
    of total: Int,
    as role: EvaluationLog.Annotation.Role
  ) {
    guard count < total else { return annotate(keyword, .all, as: role) }
    let start = log.positions.count
    if count > 0 {
      for position in 0 ..< total where positions.contains(position) {
        log.positions.append(Int32(truncatingIfNeeded: position))
      }
    }
    annotate(
      keyword,
      .listed(
        start: Int32(truncatingIfNeeded: start),
        count: Int32(truncatingIfNeeded: count)
      ),
      as: role
    )
  }

  /// The members or elements that annotations made since `start` say are evaluated, or `nil` if
  /// `unevaluatedProperties` or `unevaluatedItems` has already dealt with the others.
  func evaluatedPositions(
    since start: Int,
    evaluated: EvaluationLog.Annotation.Role,
    unevaluated: EvaluationLog.Annotation.Role,
    of total: Int
  ) -> PositionSet? {
    var result = PositionSet()
    var next = Int(location.lastAnnotation)
    while next >= start {
      let annotation = log.annotations[next]
      if annotation.role == unevaluated { return nil }
      if annotation.role == evaluated {
        switch annotation.value {
        case .all: result.insert(allBelow: total)
        case .first(let count): result.insert(allBelow: Int(count))
        case .listed(let start, let count):
          for position in log.positions[Int(start) ..< Int(start) + Int(count)] {
            result.insert(Int(position))
          }
        case .keywordValue: break
        }
      }
      next = Int(annotation.previous)
    }
    return result
  }

  // MARK: - Failures

  var failureCount: Int { log.failures.count }

  /// Records that a schema or keyword failed, because of the failures since `cause` if given. The
  /// source can describe the failure from the instance and the detail.
  mutating func fail(
    _ source: any FailureSource,
    detail: Int = 0,
    causedByFailuresSince cause: Int? = nil,
    target: Unmanaged<CompiledSchema>? = nil
  ) -> Outcome {
    let reason = EvaluationLog.Failure.Reason.described(detail: Int32(truncatingIfNeeded: detail))
    record(source, reason, since: cause ?? log.failures.count, target: target)
    return .invalid
  }

  /// Records that a keyword failed because of an issue that it can't work out again.
  mutating func fail(_ keyword: any FailureSource, _ issue: ValidationIssue) -> Outcome {
    record(keyword, .issue(issue), since: log.failures.count)
    return issue.isEvaluationFailure ? .incomplete : .invalid
  }

  /// The outcome of a keyword that fails if any subschema it applied since `mark` did.
  mutating func conclude(_ keyword: any FailureSource, since mark: Int) -> Outcome {
    log.failures.count > mark ? fail(keyword, causedByFailuresSince: mark) : .valid
  }

  /// The outcome of a keyword whose last subschema couldn't be evaluated. That is all there is to
  /// say about the keyword, so failures of other subschemas since `mark` are dropped.
  mutating func abandon(
    _ keyword: any FailureSource,
    since mark: Int,
    target: Unmanaged<CompiledSchema>? = nil
  ) -> Outcome {
    let cause = Int(log.failures.last?.count ?? 0)
    log.failures.removeSubrange(mark ..< log.failures.count - cause)
    record(keyword, .incomplete, since: mark, target: target)
    return .incomplete
  }

  private mutating func record(
    _ source: any FailureSource,
    _ reason: EvaluationLog.Failure.Reason,
    since cause: Int,
    target: Unmanaged<CompiledSchema>? = nil
  ) {
    log.failures.append(
      EvaluationLog.Failure(
        source: source,
        reason: reason,
        path: currentPath(),
        count: Int32(truncatingIfNeeded: log.failures.count - cause + 1),
        target: target
      )
    )
  }

  /// Drops the failures of a subschema that didn't need to be valid.
  mutating func discardFailures(since mark: Int) {
    log.failures.removeLast(log.failures.count - mark)
  }

  // MARK: - Locations

  /// The index of the current location in the log's paths, which it is added to if necessary.
  private mutating func currentPath() -> Int32 {
    if let path = location.path { return path }
    // The enclosing locations that are missing are the innermost ones.
    var parent = EvaluationLog.root
    var first = enclosingLocations.count
    while first > 0 {
      if let path = enclosingLocations[first - 1].path {
        parent = path
        break
      }
      first -= 1
    }
    for index in first ..< enclosingLocations.count {
      parent = addPath(parent: parent, position: enclosingLocations[index].position)
      enclosingLocations[index].path = parent
    }
    let path = addPath(parent: parent, position: location.position)
    location.path = path
    return path
  }

  private mutating func addPath(parent: Int32, position: Int32) -> Int32 {
    log.paths.append(EvaluationLog.PathStep(parent: parent, position: position))
    return Int32(truncatingIfNeeded: log.paths.count - 1)
  }

  // MARK: - References

  /// A reference that is being followed.
  private struct ActiveReference {
    let target: Unmanaged<CompiledSchema>
    /// How deep in the instance the reference was followed.
    let depth: Int
    let scopeCount: Int
  }

  /// Applies the target of a reference, or returns `nil` if that would repeat an evaluation
  /// that is still in progress.
  mutating func follow(
    _ reference: String,
    to target: CompiledSchema,
    instance: JSONValue
  ) -> Outcome? {
    log.mayRepeatAnnotations = true
    // Targets that can't be part of a loop aren't tracked.
    guard target.appliesInPlace else {
      return apply(target, to: instance, reference: reference)
    }

    // References that were followed for the same location are the innermost ones. Stopping at
    // the first other location keeps deeply recursive instances cheap.
    let depth = enclosingLocations.count
    for active in activeReferences.reversed() {
      guard active.depth == depth else { break }
      if active.target._withUnsafeGuaranteedRef({ $0.isSameSchema(as: target) }),
        // An anchor that has since come into scope can lead a `$dynamicRef` elsewhere.
        !dynamicScope.hasNewAnchors(in: target.context, since: active.scopeCount)
      {
        return nil
      }
    }

    activeReferences.append(
      ActiveReference(
        target: Unmanaged.passUnretained(target),
        depth: depth,
        scopeCount: dynamicScope.count
      )
    )
    let outcome = apply(target, to: instance, reference: reference)
    activeReferences.removeLast()
    return outcome
  }

  /// Records that a reference leads back to itself without moving into the instance. A loop has
  /// no outcome, so it must not count as a failure that `not` could turn into success.
  mutating func failLoop(_ keyword: any FailureSource) -> Outcome {
    let mark = log.failures.count
    record(keyword, .referenceLoop, since: mark)
    return abandon(keyword, since: mark)
  }

  // MARK: - Recording

  /// A completed evaluation of a subschema, with its part of the log.
  struct RecordedEvaluation {
    let schema: CompiledSchema
    let instance: JSONValue
    let outcome: Outcome
    let path: Int32
    let log: EvaluationLog
    let children: [RecordedEvaluation]
    let reference: String?
  }

  mutating func startRecording() {
    recordings = [[]]
  }

  /// Ends recording and returns the evaluations of the root schema's subschemas.
  mutating func finishRecording() -> [RecordedEvaluation] {
    recordings.popLast() ?? []
  }

  private mutating func record(
    _ schema: CompiledSchema,
    instance: JSONValue,
    reference: String?
  ) -> Outcome {
    let annotationCount = log.annotations.count
    let positionCount = log.positions.count
    let failureCount = log.failures.count
    recordings.append([])
    let outcome = schema.evaluate(instance, in: &self)
    let children = recordings.removeLast()

    var part = EvaluationLog()
    part.annotations = ContiguousArray(log.annotations[annotationCount...])
    part.positions = ContiguousArray(log.positions[positionCount...])
    part.firstPosition = positionCount
    part.failures = ContiguousArray(log.failures[failureCount...])
    part.mayRepeatAnnotations = log.mayRepeatAnnotations
    let evaluation = RecordedEvaluation(
      schema: schema,
      instance: instance,
      outcome: outcome,
      path: currentPath(),
      log: part,
      children: children,
      reference: reference
    )
    recordings[recordings.count - 1].append(evaluation)
    return outcome
  }
}

/// What the keywords of one schema object found out about the instance so far, for the keywords
/// beside them that depend on it.
package struct SiblingResults {
  /// How many annotations there were before the first keyword.
  let firstAnnotation: Int
  /// Whether `minContains` allows `contains` to match nothing.
  let allowsNoMatches: Bool
  /// Whether the instance is a string with a `contentMediaType`.
  var hasMediaType = false
  /// Whether `if` succeeded.
  var condition: Bool?
  /// How many elements `prefixItems` applied to, if it succeeded.
  var prefixItemCount = 0
  /// How many elements `contains` matched, if it succeeded.
  var matchCount: Int?
  /// The members that `properties` and `patternProperties` applied to.
  var namedMembers = PositionSet()
}
