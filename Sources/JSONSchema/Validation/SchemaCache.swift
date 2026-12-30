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
  case ignored(any Keyword)

  var diagnosticChildren: [Schema] {
    switch self {
    case .condition(let value): value.diagnosticChildren
    case .then(let value): value.diagnosticChildren
    case .otherwise(let value): value.diagnosticChildren
    case .contains(let value): value.diagnosticChildren
    case .applicator(let value): value.diagnosticChildren
    case .reference, .format, .assertion, .metadata, .content, .ignored: []
    }
  }

  var keyword: any Keyword {
    switch self {
    case .condition(let value): value
    case .then(let value): value
    case .otherwise(let value): value
    case .contains(let value): value
    case .reference(let value): value
    case .applicator(let value): value
    case .format(let value): value
    case .assertion(let value): value
    case .metadata(let value): value
    case .content(let value, _): value
    case .ignored(let value): value
    }
  }
}

struct KeywordStep: Sendable {
  let name: String
  let invocation: KeywordInvocation
}

struct KeywordPlan: Sendable {
  private(set) var steps: [KeywordStep] = []
  private(set) var minContainsIsZero = false
  private let hasContentMediaType: Bool
  private let reservedCapacity: Int

  init(schemaValue: JSONValue.Object) {
    hasContentMediaType = schemaValue[Keywords.ContentMediaType.name] != nil
    // A schema may contain arbitrarily many unknown keywords; only reserve for
    // a bounded number of known keywords, and only after seeing the first.
    reservedCapacity = min(schemaValue.count, 64)
  }

  /// Classify each keyword once as it is constructed. The resulting array owns
  /// the original keyword values, including ignored serialization-only ones.
  mutating func append(_ keyword: any Keyword) {
    if steps.isEmpty { steps.reserveCapacity(reservedCapacity) }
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
    default: invocation = .ignored(keyword)
    }
    if keyword is Keywords.MinContains && keyword.value.exactInteger == 0 {
      minContainsIsZero = true
    }
    steps.append(.init(name: type(of: keyword).name, invocation: invocation))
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
  /// Locations are keyed by keyword name so lookups stay constant-time for schemas with very
  /// many unknown keywords. A cached `nil` is a result, not a miss.
  private struct State: Sendable {
    var keywordLocations: [String: URL?] = [:]
    var errorLocations: [String: URL?] = [:]
    var selfLocation: URL??
    var anchorScope: (version: Int, scope: Context.DynamicScope)?
  }

  private let state: LockIsolated<State>?
  let preparedLocationIdentity: PreparedLocationIdentity?

  init(preparesLocations: Bool = false, retainsLegacyCache: Bool = true) {
    state = retainsLegacyCache ? LockIsolated(State()) : nil
    preparedLocationIdentity = preparesLocations ? PreparedLocationIdentity() : nil
  }

  /// Outer nil means the prepared location table is absent or lacks this key.
  /// Inner nil is the already-computed absence of an absolute location.
  func frozenKeywordLocation(named name: String) -> URL?? {
    guard let id = preparedLocationIdentity, let graph = Context.preparedDiagnostics
    else { return nil }
    return graph.keywordLocation(for: id, name: name)
  }

  func frozenDynamicScopes() -> [Context.DynamicScope]? {
    guard let id = preparedLocationIdentity, let graph = Context.preparedDiagnostics
    else { return nil }
    return graph.dynamicScopes(for: id)
  }

  func frozenSelfLocation() -> URL?? {
    guard let id = preparedLocationIdentity, let graph = Context.preparedDiagnostics
    else { return nil }
    return graph.selfLocation(for: id)
  }

  func keywordLocation(named name: String, compute: () -> URL?) -> URL? {
    guard let state else { return compute() }
    if let cached = state.read({ $0.keywordLocations[name] }) { return cached }

    let location = compute()
    return state.withLock { state in
      if let existing = state.keywordLocations[name] { return existing }
      state.keywordLocations.updateValue(location, forKey: name)
      return location
    }
  }

  /// Locations attached to errors are derived from the full pointer, not the resource root.
  func errorLocation(named name: String, compute: () -> URL?) -> URL? {
    guard let state else { return compute() }
    if let cached = state.read({ $0.errorLocations[name] }) { return cached }

    let location = compute()
    return state.withLock { state in
      if let existing = state.errorLocations[name] { return existing }
      state.errorLocations.updateValue(location, forKey: name)
      return location
    }
  }

  func selfLocation(compute: () -> URL?) -> URL? {
    guard let state else { return compute() }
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
    guard let state else { return compute() }
    if let cached = state.read({ $0.anchorScope }), cached.version == version {
      return cached.scope
    }

    let scope = compute()
    state.withLock { $0.anchorScope = (version, scope) }
    return scope
  }
}
