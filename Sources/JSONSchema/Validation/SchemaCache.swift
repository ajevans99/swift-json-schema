import Foundation

/// How an ``ObjectSchema`` evaluates one of its keywords, decided once instead of by dynamic
/// casts on every validation.
enum KeywordInvocation: Sendable {
  case condition(Keywords.If)
  case then(Keywords.Then)
  case otherwise(Keywords.Else)
  case contains(Keywords.Contains)
  case reference(any ReferenceKeyword)
  case applicator(any ApplicatorKeyword)
  case format(Keywords.Format)
  case assertion(any AssertionKeyword)
  case metadata(any MetadataKeyword)
  case content(any ContentKeyword, annotates: Bool)
  case ignored
}

struct KeywordStep: Sendable {
  let name: String
  let invocation: KeywordInvocation
}

struct KeywordPlan: Sendable {
  let steps: [KeywordStep]
  let minContainsIsZero: Bool

  /// The classification order matches the precedence of the keyword protocols.
  init(keywords: [any Keyword], schemaValue: [String: JSONValue]) {
    let hasContentMediaType = schemaValue[Keywords.ContentMediaType.name] != nil
    var minContainsIsZero = false
    steps = keywords.map { keyword in
      let invocation: KeywordInvocation
      switch keyword {
      case let condition as Keywords.If: invocation = .condition(condition)
      case let then as Keywords.Then: invocation = .then(then)
      case let otherwise as Keywords.Else: invocation = .otherwise(otherwise)
      case let contains as Keywords.Contains: invocation = .contains(contains)
      case let reference as any ReferenceKeyword: invocation = .reference(reference)
      case let applicator as any ApplicatorKeyword: invocation = .applicator(applicator)
      case let format as Keywords.Format: invocation = .format(format)
      case let assertion as any AssertionKeyword: invocation = .assertion(assertion)
      case let metadata as any MetadataKeyword: invocation = .metadata(metadata)
      case let content as any ContentKeyword:
        invocation = .content(
          content,
          annotates: !(content is Keywords.ContentSchema) || hasContentMediaType
        )
      default: invocation = .ignored
      }
      if keyword is Keywords.MinContains && keyword.value.exactInteger == 0 {
        minContainsIsZero = true
      }
      return KeywordStep(name: type(of: keyword).name, invocation: invocation)
    }
    self.minContainsIsZero = minContainsIsZero
  }
}

/// The lazily computed ``KeywordPlan`` of one schema object.
///
/// The plan strongly references the schema's keywords, and every keyword references its
/// ``SchemaCache``. Keeping the plan in a separate object owned only by the schema avoids a
/// retain cycle through that cache.
struct KeywordPlanCache: Sendable {
  private let plan = LockIsolated<KeywordPlan?>(nil)

  /// Racing callers may each compute a plan; the first one stored wins.
  func keywordPlan(compute: () -> KeywordPlan) -> KeywordPlan {
    if let stored = plan.read({ $0 }) { return stored }
    let computed = compute()
    return plan.withLock { stored in
      if let stored { return stored }
      stored = computed
      return computed
    }
  }
}

/// Lazily memoized, immutable-once-computed facts about one schema object.
///
/// Absolute locations are built through `URLComponents`, which would dominate validation if
/// repeated for every instance. They cannot change after construction, so they are computed on
/// first use and shared by all keywords that have the same base URI. Values are computed outside
/// the lock and published first-wins, so a cache is a single allocation and never holds a lock
/// while calling out. Keywords reference this cache, so it must never reference keywords.
struct SchemaCache: Sendable {
  private struct Entry: Sendable {
    let name: String
    let location: URL?
  }

  private struct State: Sendable {
    var keywordLocations: [Entry] = []
    var errorLocations: [Entry] = []
    var selfLocation: URL??
    var anchorScope: (version: Int, scope: Context.DynamicScope)?
  }

  private let state = LockIsolated(State())

  func keywordLocation(named name: String, compute: () -> URL?) -> URL? {
    if let cached = state.read({ $0.keywordLocations.first { $0.name == name } }) {
      return cached.location
    }

    let location = compute()
    return state.withLock { state in
      if let existing = state.keywordLocations.first(where: { $0.name == name }) {
        return existing.location
      }
      state.keywordLocations.append(Entry(name: name, location: location))
      return location
    }
  }

  /// Locations attached to errors are derived from the full pointer, not the resource root.
  func errorLocation(named name: String, compute: () -> URL?) -> URL? {
    if let cached = state.read({ $0.errorLocations.first { $0.name == name } }) {
      return cached.location
    }

    let location = compute()
    return state.withLock { state in
      if let existing = state.errorLocations.first(where: { $0.name == name }) {
        return existing.location
      }
      state.errorLocations.append(Entry(name: name, location: location))
      return location
    }
  }

  func selfLocation(compute: () -> URL?) -> URL? {
    if let cached = state.read({ $0.selfLocation }) { return cached }

    let location = compute()
    return state.withLock { state in
      if let existing = state.selfLocation { return existing }
      state.selfLocation = .some(location)
      return location
    }
  }

  /// The dynamic anchors of this schema's resource, recomputed only when new anchors register.
  func resourceAnchorScope(
    version: Int,
    compute: () -> Context.DynamicScope
  ) -> Context.DynamicScope {
    if let cached = state.read({ $0.anchorScope }), cached.version == version {
      return cached.scope
    }

    let scope = compute()
    state.withLock { $0.anchorScope = (version, scope) }
    return scope
  }
}
