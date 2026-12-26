/// A keyword that remembers its type.
///
/// Calling a method that a protocol requires looks up the type of the object each time, which
/// takes longer than many keywords do. Nothing here is retained, so something else has to keep
/// the keyword alive.
struct TypedKeyword: Sendable {
  private let keyword: Unmanaged<any AnyObject & Sendable>
  private let keywordType: any Keyword.Type

  init(_ keyword: any Keyword) {
    self.keyword = Unmanaged.passUnretained(keyword)
    self.keywordType = type(of: keyword)
  }

  /// The keyword, if it has the given type.
  @inline(__always)
  func keyword<Definition: Keyword>(ofType type: Definition.Type) -> Unmanaged<Definition>? {
    keywordType == type ? Unmanaged.fromOpaque(keyword.toOpaque()) : nil
  }

  @inline(__always)
  func evaluate(
    _ instance: JSONValue,
    beside siblings: inout SiblingResults,
    in evaluation: inout Evaluation
  ) -> Evaluation.Outcome {
    evaluate(as: keywordType, instance, beside: &siblings, in: &evaluation)
  }

  @inline(__always)
  private func evaluate<Definition: Keyword>(
    as type: Definition.Type,
    _ instance: JSONValue,
    beside siblings: inout SiblingResults,
    in evaluation: inout Evaluation
  ) -> Evaluation.Outcome {
    keyword._withUnsafeGuaranteedRef {
      unsafeDowncast($0, to: type).evaluate(instance, beside: &siblings, in: &evaluation)
    }
  }
}

/// A check that remembers its type, for the same reason as ``TypedKeyword``.
struct TypedCheck: Sendable {
  private let check: Unmanaged<any AnyObject & Sendable>
  private let checkType: any InstanceCheck.Type

  init(_ check: any InstanceCheck) {
    self.check = Unmanaged.passUnretained(check)
    self.checkType = type(of: check)
  }

  @inline(__always)
  func accepts(_ instance: JSONValue) -> Bool { accepts(instance, as: checkType) }

  @inline(__always)
  private func accepts<Check: InstanceCheck>(_ instance: JSONValue, as type: Check.Type) -> Bool {
    check._withUnsafeGuaranteedRef { unsafeDowncast($0, to: type).accepts(instance) }
  }
}
