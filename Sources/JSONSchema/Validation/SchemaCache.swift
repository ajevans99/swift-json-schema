import Foundation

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
    var resourceAnchors: (version: Int, anchors: ResourceAnchors?)?
  }

  private let state = LockIsolated(State())

  func keywordLocation(named name: String, compute: () -> URL?) -> URL? {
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
    if let cached = state.read({ $0.errorLocations[name] }) { return cached }

    let location = compute()
    return state.withLock { state in
      if let existing = state.errorLocations[name] { return existing }
      state.errorLocations.updateValue(location, forKey: name)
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

  /// The dynamic anchors of this schema's resource, looked up again only when new anchors
  /// register.
  func resourceAnchors(
    version: Int,
    compute: () -> ResourceAnchors?
  ) -> ResourceAnchors? {
    if let cached = state.read({ $0.resourceAnchors }), cached.version == version {
      return cached.anchors
    }

    let anchors = compute()
    state.withLock { $0.resourceAnchors = (version, anchors) }
    return anchors
  }
}
