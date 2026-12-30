import Foundation

/// A retained identity token, not an address of the mutable legacy storage.
/// An inherited task-local snapshot cannot alias a later Context whose storage
/// happens to reuse an address.
final class PreparedResourceIdentity: Hashable, Sendable {
  static func == (lhs: PreparedResourceIdentity, rhs: PreparedResourceIdentity) -> Bool {
    lhs === rhs
  }

  func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// Post-preparation resource metadata and statically bound references used
/// by the complete diagnostic evaluator. This is intentionally an admission
/// boundary: dynamic references, cycles and uncertified reference graphs
/// still use the legacy reference evaluator until their semantics are frozen.
struct PreparedDiagnosticGraph: Sendable {
  private let catalogs: [PreparedResourceIdentity: ResourceCatalog]
  private let targets: [Int: Schema]
  private let referenceIDs: [URL: Int]

  init?(root: Schema, targets: [Int: Schema] = [:], referenceIDs: [URL: Int] = [:]) {
    guard let rootID = root.context.preparedResourceIdentity else { return nil }
    var catalogs = [rootID: root.context.diagnosticCatalogSnapshot()]
    for target in targets.values {
      guard let id = target.context.preparedResourceIdentity else { return nil }
      if catalogs[id] == nil {
        catalogs[id] = target.context.diagnosticCatalogSnapshot()
      }
    }
    self.catalogs = catalogs
    self.targets = targets
    self.referenceIDs = referenceIDs
  }

  func catalog(for id: PreparedResourceIdentity) -> ResourceCatalog? { catalogs[id] }

  func contains(_ id: PreparedResourceIdentity) -> Bool { catalogs.index(forKey: id) != nil }

  func target(for url: URL) -> Schema? {
    guard let id = referenceIDs[url] else { return nil }
    return targets[id]
  }

  /// Conservatively reject reference-shaped keys anywhere, including unknown
  /// or annotation data. This cannot admit an evaluator containing a live
  /// reference, even when a custom vocabulary or nested resource is present.
  static func isReferenceFree(_ schema: JSONValue) -> Bool {
    var pending = [schema]
    while let value = pending.popLast() {
      if let object = value.object {
        if object["$ref"] != nil || object["$dynamicRef"] != nil { return false }
        pending.append(contentsOf: object.values)
      } else if let array = value.array {
        pending.append(contentsOf: array)
      }
    }
    return true
  }
}
