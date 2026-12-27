/// One evaluation of a schema, and of everything it refers to, against one instance.
///
/// Keywords receive the evaluation explicitly and tell it about their findings. Everything that
/// depends on the path taken so far, such as the current location and the dynamic scope, is here
/// too, so evaluations never affect each other: not from different threads, nor when a format
/// validator starts another one.
///
/// Usually only the outcome matters. Findings are only left in a log if the evaluation records
/// them.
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
    var evaluated = EvaluatedChildren()
  }

  /// The members or elements of a location that keywords have applied subschemas to.
  struct EvaluatedChildren {
    /// Whether an `unevaluatedProperties` or `unevaluatedItems` depends on them.
    fileprivate(set) var isTracked = false
    fileprivate(set) var positions = PositionSet()
    /// Whether such a keyword in a nested schema has already dealt with all others.
    fileprivate(set) var isComplete = false
  }

  /// Whether to leave everything in the log that a report describes.
  let isRecording: Bool
  /// The risks that are certain not to concern the schemas in this evaluation.
  private let excludedRisks: EvaluationRisks
  /// Whether a failure makes the whole instance invalid, so that nothing else can matter anymore.
  private var isFailureFinal = true
  /// Whether the evaluation ended early, because it got to a reference that only one which records
  /// everything can resolve.
  private(set) var isUndecided = false

  private(set) var log = EvaluationLog()
  /// The memory of all position sets.
  var positionStorage = PositionStorage()
  private var location = Location(position: 0, path: EvaluationLog.root)
  /// How deep in the instance the location is.
  private var depth = 0
  /// The locations around it, if they are being recorded.
  private var enclosingLocations: ContiguousArray<Location> = []

  /// The dynamic scope, outermost first.
  var dynamicScope = DynamicScope()
  /// Whether it repeats an earlier evaluation, or a part of one. That has already followed all
  /// references that can add anchors to the context, so any new ones are from somewhere else and
  /// must not make a difference.
  var isRepetition = false
  /// Where references lead, including the ones that earlier evaluations have followed.
  var resolvedReferences = ResolvedReferences()
  /// Where references lead that depend on the way of this evaluation through the schema.
  private var referencesResolvedInScope = ResolvedReferences()
  /// The references that led here, outermost first.
  private var activeReferences: ContiguousArray<ActiveReference> = []

  /// The evaluations of subschemas so far, for each evaluation in progress. Empty unless they are
  /// being recorded.
  private var recordings: ContiguousArray<[RecordedEvaluation]> = []

  init(isRecording: Bool, excluding risks: EvaluationRisks = []) {
    self.isRecording = isRecording
    self.excludedRisks = risks
  }

  /// The log of the whole evaluation.
  consuming func log(endingWith outcome: Outcome) -> EvaluationLog {
    var log = log
    log.isComplete = outcome != .incomplete
    return log
  }

  // MARK: - Stopping early

  /// Whether the outcome of a schema is settled once something in it has failed.
  ///
  /// Everything has to be evaluated for a complete record. Otherwise all that could still change
  /// is that the outcome turns out to be unknown, which only matters if a failure doesn't.
  @inline(__always)
  func canStop(afterFailureDespite risks: EvaluationRisks) -> Bool {
    !isRecording && (isFailureFinal || risks.isSubset(of: excludedRisks))
  }

  /// Whether the outcome of a keyword is settled once a subschema that is enough has succeeded.
  @inline(__always)
  func canStop(afterSuccessDespite risks: EvaluationRisks) -> Bool {
    !isRecording && !location.evaluated.isTracked && risks.isSubset(of: excludedRisks)
  }

  /// Goes on after a failure that settles the outcome, as far as something with risks follows.
  mutating func continueAfterFailures() { isFailureFinal = false }

  /// Runs `body`, which applies subschemas that the instance can be valid without.
  @inline(__always)
  mutating func attempt<Result>(_ body: (inout Evaluation) -> Result) -> Result {
    let wasFailureFinal = isFailureFinal
    isFailureFinal = false
    defer { isFailureFinal = wasFailureFinal }
    return body(&self)
  }

  /// Returns the outcome of a keyword if the failure of one of its subschemas settles it. The
  /// failures since `mark` are the cause.
  @inline(never)
  mutating func settle(
    _ keyword: any Keyword & FailureSource,
    after outcome: Outcome,
    since mark: Int
  ) -> Outcome? {
    if outcome == .incomplete { return abandon(keyword, since: mark) }
    guard canStop(afterFailureDespite: keyword.context.risks) else { return nil }
    return conclude(keyword, since: mark)
  }

  // MARK: - Subschemas

  /// Applies a subschema to the instance that its parent is being applied to.
  mutating func apply(
    _ schema: CompiledSchema,
    to instance: JSONValue,
    keepingAnnotations policy: AnnotationPolicy = .ifValid,
    reference: String? = nil
  ) -> Outcome {
    guard isRecording || location.evaluated.isTracked else {
      return schema.evaluate(instance, in: &self)
    }

    let annotationCount = log.annotations.count
    let positionCount = log.positions.count
    let evaluated = location.evaluated

    let outcome =
      recordings.isEmpty
      ? schema.evaluate(instance, in: &self)
      : record(schema, instance: instance, reference: reference)

    let keepsAnnotations =
      switch policy {
      case .always: outcome != .incomplete
      case .ifValid: outcome == .valid
      case .never: false
      }
    if !keepsAnnotations {
      log.annotations.removeLast(log.annotations.count - annotationCount)
      log.positions.removeLast(log.positions.count - positionCount)
      location.evaluated = evaluated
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
    let storedCount = positionStorage.count
    depth += 1
    defer {
      depth -= 1
      positionStorage.removeAll(from: storedCount)
    }
    guard isRecording else {
      guard location.evaluated.isTracked else { return schema.evaluate(child, in: &self) }
      let enclosingLocation = location
      location = Location(position: 0)
      let outcome = schema.evaluate(child, in: &self)
      location = enclosingLocation
      return outcome
    }

    enclosingLocations.append(location)
    location = Location(position: Int32(truncatingIfNeeded: position))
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

  mutating func annotate(
    _ keyword: any AnnotatingKeyword,
    _ value: EvaluationLog.Annotation.Value = .keywordValue
  ) {
    guard isRecording else { return }
    log.annotations.append(
      EvaluationLog.Annotation(keyword: keyword, value: value, path: currentPath())
    )
  }

  /// Annotates the instance with the positions of some of its `total` members or elements.
  @inline(__always)
  mutating func annotate(
    _ keyword: any AnnotatingKeyword,
    positions: PositionSet,
    count: Int,
    of total: Int
  ) {
    if isRecording { record(keyword, positions: positions, count: count, of: total) }
  }

  @inline(never)
  private mutating func record(
    _ keyword: any AnnotatingKeyword,
    positions: PositionSet,
    count: Int,
    of total: Int
  ) {
    guard count < total else { return annotate(keyword, .all) }
    let start = log.positions.count
    if count > 0 {
      for position in 0 ..< total where positions.contains(position, in: positionStorage) {
        log.positions.append(Int32(truncatingIfNeeded: position))
      }
    }
    annotate(
      keyword,
      .listed(
        start: Int32(truncatingIfNeeded: start),
        count: Int32(truncatingIfNeeded: count)
      )
    )
  }

  // MARK: - Evaluated children

  /// Starts to keep track of evaluated children if one of a schema's keywords depends on them.
  /// Such a keyword only knows about the ones that its own schema evaluates.
  @inline(__always)
  mutating func startTracking(if isNecessary: Bool) -> EvaluatedChildren {
    let evaluated = location.evaluated
    if isNecessary {
      location.evaluated = EvaluatedChildren()
      location.evaluated.isTracked = true
    }
    return evaluated
  }

  /// Ends what ``startTracking(if:)`` started, and adds what the schema evaluated to what the
  /// schemas around it did.
  @inline(__always)
  mutating func stopTracking(_ wasNecessary: Bool, after evaluated: EvaluatedChildren) {
    guard wasNecessary else { return }
    var evaluated = evaluated
    if evaluated.isTracked {
      evaluated.positions.formUnion(location.evaluated.positions, in: &positionStorage)
      evaluated.isComplete = evaluated.isComplete || location.evaluated.isComplete
    }
    location.evaluated = evaluated
  }

  /// Takes note that a keyword applied subschemas to some children.
  @inline(__always)
  mutating func markEvaluated(_ positions: PositionSet) {
    guard location.evaluated.isTracked else { return }
    location.evaluated.positions.formUnion(positions, in: &positionStorage)
  }

  /// Takes note that a keyword applied subschemas to the first children.
  @inline(__always)
  mutating func markEvaluated(allBelow count: Int) {
    guard location.evaluated.isTracked else { return }
    location.evaluated.positions.insert(allBelow: count, in: &positionStorage)
  }

  /// Takes note that `unevaluatedProperties` or `unevaluatedItems` dealt with all other children.
  mutating func markAllEvaluated() {
    location.evaluated.isComplete = true
  }

  /// The children that have been evaluated, or `nil` if there is nothing left to do about others.
  var evaluatedPositions: PositionSet? {
    location.evaluated.isComplete ? nil : location.evaluated.positions
  }

  // MARK: - Failures

  /// The number of failures so far, except for discarded ones.
  private(set) var failureCount = 0

  /// Records that a schema or keyword failed, because of the failures since `cause` if given. The
  /// source can describe the failure from the instance and the detail.
  @inline(__always)
  mutating func fail(
    _ source: any FailureSource,
    detail: Int = 0,
    causedByFailuresSince cause: Int? = nil,
    target: Unmanaged<CompiledSchema>? = nil
  ) -> Outcome {
    if isRecording {
      let reason = EvaluationLog.Failure.Reason.described(
        detail: Int32(truncatingIfNeeded: detail)
      )
      record(source, reason, since: cause ?? failureCount, target: target)
    } else {
      failureCount += 1
    }
    return .invalid
  }

  /// Records that a keyword failed because of an issue that it can't work out again.
  mutating func fail(_ keyword: any FailureSource, _ issue: ValidationIssue) -> Outcome {
    record(keyword, .issue(issue), since: failureCount)
    return issue.isEvaluationFailure ? .incomplete : .invalid
  }

  /// The outcome of a keyword that fails if any subschema it applied since `mark` did.
  @inline(__always)
  mutating func conclude(_ keyword: any FailureSource, since mark: Int) -> Outcome {
    failureCount > mark ? fail(keyword, causedByFailuresSince: mark) : .valid
  }

  /// The outcome of a keyword whose last subschema couldn't be evaluated. That is all there is to
  /// say about the keyword, so failures of other subschemas since `mark` are dropped.
  mutating func abandon(
    _ keyword: any FailureSource,
    since mark: Int,
    target: Unmanaged<CompiledSchema>? = nil
  ) -> Outcome {
    if isRecording {
      let cause = Int(log.failures.last?.count ?? 0)
      log.failures.removeSubrange(mark ..< log.failures.count - cause)
      failureCount = log.failures.count
    }
    record(keyword, .incomplete, since: mark, target: target)
    return .incomplete
  }

  @inline(never)
  private mutating func record(
    _ source: any FailureSource,
    _ reason: EvaluationLog.Failure.Reason,
    since cause: Int,
    target: Unmanaged<CompiledSchema>? = nil
  ) {
    failureCount += 1
    guard isRecording else { return }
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
    if isRecording { log.failures.removeLast(failureCount - mark) }
    failureCount = mark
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

  /// Ends the evaluation without an outcome.
  mutating func giveUp() { isUndecided = true }

  /// Takes note of the anchors that following a reference may have added to the context.
  mutating func takeNoteOfAnchors(in context: Context) {
    if !isRepetition { dynamicScope.refresh(context) }
  }

  /// Where a reference is known to lead.
  @inline(__always)
  func target(of reference: ObjectIdentifier, isDynamic: Bool) -> Unmanaged<CompiledSchema>? {
    if let known = resolvedReferences[reference], dynamicScope.isUnchanged(known.scope) {
      return known.schema
    }
    guard isDynamic, let known = referencesResolvedInScope[reference],
      dynamicScope.isUnchanged(known.scope)
    else { return nil }
    return known.schema
  }

  /// Remembers where a reference leads, also for later evaluations if they can make use of it.
  mutating func setTarget(_ target: ResolvedReferences.Target, of reference: ObjectIdentifier) {
    // Evaluations that enter a context in different places would replace each other's target.
    let isKnownElsewhere =
      resolvedReferences[reference]?.scope.isAsRecent(as: target.scope) ?? false
    if target.scope.isTransferable, !isKnownElsewhere {
      resolvedReferences[reference] = target
    } else {
      referencesResolvedInScope[reference] = target
    }
  }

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
    for active in activeReferences.reversed() {
      guard active.depth == depth else { break }
      if active.target._withUnsafeGuaranteedRef({ $0.isSameSchema(as: target) }),
        // An anchor that has since come into scope can lead a `$dynamicRef` elsewhere.
        !dynamicScope.hasNewAnchors(in: target.context, since: active.scopeCount)
      {
        return nil
      }
    }

    if activeReferences.isEmpty { activeReferences.reserveCapacity(8) }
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
    let mark = failureCount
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
  /// Whether `minContains` allows `contains` to match nothing.
  let allowsNoMatches: Bool
  /// Whether it matters how many elements `contains` matches.
  let countsMatches: Bool
  /// Whether the instance is a string with a `contentMediaType`.
  var hasMediaType = false
  /// Whether `if` succeeded.
  var condition: Bool?
  /// How many elements `prefixItems` applied to, if it succeeded, or the schemas in an array of
  /// draft 7's `items`, whether or not they did.
  var prefixItemCount = 0
  /// How many elements `contains` matched, if it succeeded.
  var matchCount: Int?
  /// The members that `properties` and `patternProperties` applied to.
  var namedMembers = PositionSet()
  /// Which of the first 64 schemas of `properties` applied to a member.
  var foundProperties: UInt64 = 0
}
