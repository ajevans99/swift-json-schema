/// What an ``Evaluation`` found out, in the order it did.
///
/// Records refer to keywords and to places in the instance instead of describing them, so that
/// writing one costs next to nothing. An evaluation writes many records that nobody will look
/// at: those of branches that turn out not to apply, and annotations and errors that the caller
/// doesn't ask for. ``EvaluationReport`` builds the public descriptions on demand.
struct EvaluationLog: Sendable {
  /// One step from the root of the instance to a location inside it.
  ///
  /// Locations are identified by the index of their last step; ``root`` stands for the instance
  /// itself.
  struct PathStep: Hashable, Sendable {
    let parent: Int32
    /// The position of a member or element, or the complement of the position of a member whose
    /// name is meant instead of its value.
    let position: Int32
  }

  static let root: Int32 = -1

  struct Annotation: Sendable {
    /// What the value of an annotation is, in terms of the keyword and the instance.
    enum Value: Sendable {
      /// The value of the keyword itself, as for `title`.
      case keywordValue
      /// Every member or element of the instance.
      case all
      /// The first elements of the instance.
      case first(Int32)
      /// The positions in this range of ``EvaluationLog/positions``.
      case listed(start: Int32, count: Int32)
    }

    /// The owner of the log keeps the schema alive. Not retaining the keyword means that copying
    /// and dropping records needs no reference counting.
    unowned(unsafe) let keyword: any AnnotatingKeyword
    let value: Value
    let path: Int32
  }

  struct Failure: Sendable {
    enum Reason: Sendable {
      /// The source can describe the failure from the instance and this detail. It doesn't have to
      /// unless someone reads the error.
      case described(detail: Int32)
      indirect case issue(ValidationIssue)
      /// A subschema couldn't be evaluated.
      case incomplete
      case referenceLoop
    }

    /// The owner of the log keeps the schema alive.
    unowned(unsafe) let source: any FailureSource
    let reason: Reason
    let path: Int32
    /// The number of records that describe this failure: the ones that caused it, which come
    /// directly before it, and itself.
    let count: Int32
    /// The target of a reference, for failures caused by applying it.
    let target: Unmanaged<CompiledSchema>?
  }

  var paths: ContiguousArray<PathStep> = []
  var annotations: ContiguousArray<Annotation> = []
  var positions: ContiguousArray<Int32> = []
  /// Where ``positions`` starts in the log it was copied from.
  var firstPosition = 0
  var failures: ContiguousArray<Failure> = []
  /// Whether a reference was followed. Only then can a schema apply to the same location twice.
  var mayRepeatAnnotations = false
  /// Whether the evaluation had an outcome.
  var isComplete = true
}

extension EvaluationLog {
  /// The positions of the elements or members that an annotation lists.
  func positions(_ value: Annotation.Value) -> ArraySlice<Int32> {
    guard case .listed(let start, let count) = value else { return [] }
    let first = Int(start) - firstPosition
    return ArraySlice(positions[first ..< first + Int(count)])
  }
}

/// A keyword that can leave an annotation.
protocol AnnotatingKeyword: AnyObject, Sendable {
  var context: KeywordContext { get }

  /// Where annotations say that the keyword is.
  var annotationLocation: KeywordContext.Location { get }

  /// Makes an annotation about the part of an instance at some location. The source is where the
  /// keyword is.
  func makeAnnotation(
    _ value: EvaluationLog.Annotation.Value,
    of instance: JSONValue,
    at location: JSONPointer,
    from source: KeywordContext.Location,
    in log: EvaluationLog
  ) -> any AnyAnnotation

  /// The value that the annotation has as JSON.
  func jsonValue(
    _ value: EvaluationLog.Annotation.Value,
    of instance: JSONValue,
    in log: EvaluationLog
  ) -> JSONValue
}

/// A schema or keyword that can fail.
protocol FailureSource: AnyObject, Sendable {
  /// What errors call it.
  var errorKeyword: KeywordIdentifier { get }

  /// Where errors say that it is.
  func errorLocation(for reason: EvaluationLog.Failure.Reason) -> KeywordContext.Location

  /// Describes a failure that was recorded without an issue. It doesn't list the failures that
  /// caused it.
  func issue(with instance: JSONValue, detail: Int) -> ValidationIssue

  /// The message of an error about a failure, and the errors that it lists, given all causes.
  func describe(
    _ reason: EvaluationLog.Failure.Reason,
    of instance: JSONValue,
    causes: [ValidationError]
  ) -> (message: String, errors: [ValidationError]?)
}
