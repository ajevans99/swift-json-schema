import Foundation

/// How an ``ObjectSchema`` evaluates one of its keywords, decided once instead of by dynamic
/// casts on every validation.
enum KeywordInvocation {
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

struct KeywordStep {
  let name: String
  let invocation: KeywordInvocation
}

struct KeywordPlan {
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
final class KeywordPlanCache: @unchecked Sendable {
  private var plan: KeywordPlan?

  func keywordPlan(compute: () -> KeywordPlan) -> KeywordPlan {
    let lock = StripedLock.lock(for: self)
    lock.lock()
    if let plan {
      lock.unlock()
      return plan
    }
    lock.unlock()

    let computed = compute()
    lock.lock()
    if plan == nil { plan = computed }
    let result = plan ?? computed
    lock.unlock()
    return result
  }
}

/// Lazily memoized, immutable-once-computed facts about one schema object.
///
/// Absolute locations are built through `URLComponents`, which would dominate validation if
/// repeated for every instance. They cannot change after construction, so they are computed on
/// first use and shared by all keywords that have the same base URI. Critical sections are tiny
/// and use shared striped locks, so a cache costs one allocation. Keywords reference this cache,
/// so it must never reference keywords.
final class SchemaCache: @unchecked Sendable {
  private var keywordLocations: [(name: String, location: URL?)] = []
  private var errorLocations: [(name: String, location: URL?)] = []
  private var selfLocation: URL??
  private var anchorScope: (version: Int, scope: Context.DynamicScope)?

  private var lock: NSLock { StripedLock.lock(for: self) }

  func keywordLocation(named name: String, compute: () -> URL?) -> URL? {
    let lock = self.lock
    lock.lock()
    for entry in keywordLocations where entry.name == name {
      lock.unlock()
      return entry.location
    }
    lock.unlock()

    let location = compute()
    lock.lock()
    if !keywordLocations.contains(where: { $0.name == name }) {
      keywordLocations.append((name, location))
    }
    lock.unlock()
    return location
  }

  /// Locations attached to errors are derived from the full pointer, not the resource root.
  func errorLocation(named name: String, compute: () -> URL?) -> URL? {
    let lock = self.lock
    lock.lock()
    for entry in errorLocations where entry.name == name {
      lock.unlock()
      return entry.location
    }
    lock.unlock()

    let location = compute()
    lock.lock()
    if !errorLocations.contains(where: { $0.name == name }) {
      errorLocations.append((name, location))
    }
    lock.unlock()
    return location
  }

  func selfLocation(compute: () -> URL?) -> URL? {
    let lock = self.lock
    lock.lock()
    if let cached = selfLocation {
      lock.unlock()
      return cached
    }
    lock.unlock()

    let location = compute()
    lock.lock()
    if selfLocation == nil { selfLocation = .some(location) }
    lock.unlock()
    return location
  }

  /// The dynamic anchors of this schema's resource, recomputed only when new anchors register.
  func resourceAnchorScope(
    version: Int,
    compute: () -> Context.DynamicScope
  ) -> Context.DynamicScope {
    let lock = self.lock
    lock.lock()
    if let anchorScope, anchorScope.version == version {
      lock.unlock()
      return anchorScope.scope
    }
    lock.unlock()

    let scope = compute()
    lock.lock()
    anchorScope = (version, scope)
    lock.unlock()
    return scope
  }
}
