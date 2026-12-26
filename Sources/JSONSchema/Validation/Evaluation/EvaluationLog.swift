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

/// A keyword that can leave an annotation.
protocol AnnotatingKeyword: AnyObject, Sendable {
  var context: KeywordContext { get }

  func makeAnnotation(
    _ value: EvaluationLog.Annotation.Value,
    at location: AnnotatedLocation
  ) -> any AnyAnnotation
}

/// A schema or keyword that can fail.
protocol FailureSource: AnyObject, Sendable {
  /// Describes a failure that was recorded without an issue. It doesn't list the failures that
  /// caused it.
  func issue(with instance: JSONValue, detail: Int) -> ValidationIssue

  /// Makes an error from a failure of a schema that evaluations got to through a reference, if
  /// there is one. The errors that caused it can be made with the last reference to them.
  func makeError(
    _ failure: EvaluationLog.Failure,
    at location: InstanceLocations.Location,
    through reference: FollowedReference?,
    causes: (FollowedReference?) -> [ValidationError]
  ) -> ValidationError
}

/// How evaluations got to a schema. Errors in it say that they are inside of the reference.
struct FollowedReference {
  /// Where the reference is, seen from the root of the first document.
  let location: JSONPointer
  /// Where the schema that it leads to is in its own document.
  let target: JSONPointer

  func location(of pointer: JSONPointer) -> JSONPointer {
    location.appending(pointer: pointer.relative(toBase: target))
  }
}

extension FollowedReference? {
  func location(of pointer: JSONPointer) -> JSONPointer {
    self?.location(of: pointer) ?? pointer
  }
}
