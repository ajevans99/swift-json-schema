import Foundation

/// A document, or a schema inside one with its own `$id`, that references are relative to.
final class SchemaResource: Sendable {
  let uri: URL
  /// The URI without its fragment, if it has one.
  let url: URL

  private struct State: Sendable {
    var anchors: (version: Int, anchors: ResourceAnchors?)?
    /// What comes before the pointer in locations inside the resource.
    var locationPrefix: String??
  }

  private let state = LockIsolated(State())

  init(uri: URL) {
    self.uri = uri
    self.url = uri.withoutFragment ?? uri
  }

  /// Runs `body` while no other thread does. It must not use the resource.
  func synchronized<Result: Sendable>(_ body: () -> Result) -> Result {
    state.withLock { _ in body() }
  }

  /// The dynamic anchors of the resource, including at least the ones in a version of the
  /// context's anchors. They are only looked up again if that is newer.
  func anchors(in context: Context, version: Int) -> ResourceAnchors? {
    if let known = state.read({ $0.anchors }), known.version >= version { return known.anchors }
    let current = context.dynamicAnchors(of: url)
    return state.withLock {
      if let known = $0.anchors, known.version > current.version { return known.anchors }
      $0.anchors = current
      return current.anchors
    }
  }

  /// The location with a pointer from the root of the resource.
  func location(of pointer: JSONPointer) -> URL? {
    let fragment = pointer.jsonPointerString
    // Putting a URL together from its components takes many times as long as parsing it, so do
    // that only once unless the fragment has to be escaped.
    guard fragment.utf8.allSatisfy(\.isUnescapedInFragment) else {
      return pointer.absoluteLocation(relativeTo: url)
    }
    return locationPrefix.flatMap { URL(string: $0 + fragment) }
  }

  /// The location that references find an anchor of the resource by, unless its name can't be part
  /// of a URL.
  func location(ofAnchor name: String) -> URL? {
    var components = URLComponents(url: uri, resolvingAgainstBaseURL: true)
    components?.fragment = name
    return components?.url
  }

  private var locationPrefix: String? {
    if let known = state.read({ $0.locationPrefix }) { return known }
    let prefix = JSONPointer().absoluteLocation(relativeTo: url)?.absoluteString
    state.withLock { $0.locationPrefix = .some(prefix) }
    return prefix
  }
}

extension UInt8 {
  /// Whether an ASCII character is certain to appear unchanged in the fragment of a URL.
  var isUnescapedInFragment: Bool {
    switch self {
    case UInt8(ascii: "a") ... UInt8(ascii: "z"), UInt8(ascii: "A") ... UInt8(ascii: "Z"),
      UInt8(ascii: "0") ... UInt8(ascii: "9"), UInt8(ascii: "/"), UInt8(ascii: "$"),
      UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "~"):
      true
    default: false
    }
  }
}
