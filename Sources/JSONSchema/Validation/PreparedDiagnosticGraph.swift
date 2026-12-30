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

/// A location cache group belongs to one schema object and one resource base.
/// Both diagnostic errors and annotations use the same physical pointer.
final class PreparedLocationIdentity: Hashable, Sendable {
  static func == (lhs: PreparedLocationIdentity, rhs: PreparedLocationIdentity) -> Bool {
    lhs === rhs
  }

  func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

struct PreparedLocationRequest: Sendable {
  let identity: PreparedLocationIdentity
  let location: JSONPointer
  let baseURI: URL
  let keywordNames: [String]
}

/// Immutable, already-rendered locations. Missing keys (e.g. a lookup for an
/// absent sibling annotation) can still be derived from the frozen catalog.
struct PreparedLocations: Sendable {
  let selfLocation: URL?
  let keywords: [JSONKey: URL?]

  init(request: PreparedLocationRequest, catalog: ResourceCatalog) {
    let resource = request.baseURI.withoutFragment ?? request.baseURI
    let resourceRoot = catalog.identifiers[resource]?.pointer ?? .init()
    let relative = request.location.relative(toBase: resourceRoot).jsonPointerString
    var components = URLComponents(url: resource, resolvingAgainstBaseURL: true)
    components?.fragment = relative
    selfLocation = components?.url

    var keywords: [JSONKey: URL?] = [:]
    keywords.reserveCapacity(request.keywordNames.count)
    for name in request.keywordNames {
      // A resource root deeper than the schema's pointer can only be a
      // pathological alias. Preserve the exact general pointer rule for it.
      let absolute: URL?
      if resourceRoot.path.count > request.location.path.count {
        absolute = catalog.absoluteLocation(
          for: request.location.appending(.key(name)),
          relativeTo: request.baseURI
        )
      } else {
        components?.fragment = relative + "/" + JSONPointer.escapeToken(name)
        absolute = components?.url
      }
      keywords.updateValue(absolute, forKey: JSONKey(name))
    }
    self.keywords = keywords
  }
}

/// Post-preparation resource metadata and statically bound references used
/// by the complete diagnostic evaluator. This is intentionally an admission
/// boundary: uncertified resource and reference graphs still use the legacy
/// evaluator until their identities and scopes can be frozen.
struct PreparedDiagnosticGraph: Sendable {
  private struct DynamicScopeKey: Hashable, Sendable {
    let identity: PreparedResourceIdentity
    let resource: URL
    let document: URL
  }

  /// Immutable reference storage keeps the task-local handle one word even
  /// for large plans. It has no mutation API or unchecked Sendable conformance.
  private final class Storage: Sendable {
    let root: Schema
    let catalogs: [PreparedResourceIdentity: ResourceCatalog]
    let targets: [Int: Schema]
    let referenceIDs: [URL: Int]
    let failures: [URL: ValidationIssue]
    let dynamicTargets: [Context.DynamicTargetKey: Schema]
    let usesDynamicScopes: Bool
    let dynamicScopes: [DynamicScopeKey: Context.DynamicScope]
    let locations: [PreparedLocationIdentity: PreparedLocations]

    init(
      root: Schema,
      catalogs: [PreparedResourceIdentity: ResourceCatalog],
      targets: [Int: Schema],
      referenceIDs: [URL: Int],
      failures: [URL: ValidationIssue],
      dynamicTargets: [Context.DynamicTargetKey: Schema],
      usesDynamicScopes: Bool,
      dynamicScopes: [DynamicScopeKey: Context.DynamicScope],
      locations: [PreparedLocationIdentity: PreparedLocations]
    ) {
      self.root = root
      self.catalogs = catalogs
      self.targets = targets
      self.referenceIDs = referenceIDs
      self.failures = failures
      self.dynamicTargets = dynamicTargets
      self.usesDynamicScopes = usesDynamicScopes
      self.dynamicScopes = dynamicScopes
      self.locations = locations
    }
  }

  private let storage: Storage

  init?(
    root: Schema,
    targets: [Int: Schema] = [:],
    referenceIDs: [URL: Int] = [:],
    failures: [URL: ValidationIssue] = [:],
    dynamicTargets: [Context.DynamicTargetKey: Schema] = [:],
    usesDynamicScopes: Bool = false
  ) {
    guard let rootID = root.context.preparedResourceIdentity,
      targets.values.allSatisfy({ $0.context.preparedResourceIdentity != nil }),
      dynamicTargets.values.allSatisfy({ $0.context.preparedResourceIdentity != nil })
    else { return nil }
    var catalogs: [PreparedResourceIdentity: ResourceCatalog] = [:]
    var locations: [PreparedLocationIdentity: PreparedLocations] = [:]
    func capture(_ context: Context, id: PreparedResourceIdentity) {
      let (catalog, requests) = context.takeDiagnosticSnapshot()
      catalogs[id] = catalog
      for request in requests {
        locations[request.identity] = PreparedLocations(request: request, catalog: catalog)
      }
    }
    capture(root.context, id: rootID)
    for target in Array(targets.values) + dynamicTargets.values {
      guard let id = target.context.preparedResourceIdentity else { return nil }
      if catalogs[id] == nil {
        capture(target.context, id: id)
      }
    }
    var dynamicScopes: [DynamicScopeKey: Context.DynamicScope] = [:]
    if usesDynamicScopes {
      for (identity, catalog) in catalogs {
        for (resource, anchors) in catalog.dynamicAnchors {
          // Current admission permits a single resource and its document
          // aliases; all lookups reuse this immutable projection.
          for document in catalog.documents.keys {
            let key = DynamicScopeKey(identity: identity, resource: resource, document: document)
            dynamicScopes[key] = anchors.mapValues {
              (document: document, pointer: $0.pointer, baseURI: $0.baseURI)
            }
          }
        }
      }
    }
    self.storage = Storage(
      root: root,
      catalogs: catalogs,
      targets: targets,
      referenceIDs: referenceIDs,
      failures: failures,
      dynamicTargets: dynamicTargets,
      usesDynamicScopes: usesDynamicScopes,
      dynamicScopes: dynamicScopes,
      locations: locations
    )
  }

  /// The root and statically bound targets share the same prepared compiler
  /// context whenever possible. The caller need not retain a second root.
  var rootSchema: Schema { storage.root }

  func catalog(for id: PreparedResourceIdentity) -> ResourceCatalog? { storage.catalogs[id] }

  func contains(_ id: PreparedResourceIdentity) -> Bool {
    storage.catalogs.index(forKey: id) != nil
  }

  func keywordLocation(for id: PreparedLocationIdentity, name: String) -> URL?? {
    guard let locations = storage.locations[id] else { return nil }
    return locations.keywords[JSONKey(name)]
  }

  func selfLocation(for id: PreparedLocationIdentity) -> URL?? {
    guard let locations = storage.locations[id] else { return nil }
    return .some(locations.selfLocation)
  }

  var usesDynamicScopes: Bool { storage.usesDynamicScopes }

  func dynamicScope(
    for identity: PreparedResourceIdentity,
    resource: URL,
    document: URL
  ) -> Context.DynamicScope? {
    storage.dynamicScopes[.init(identity: identity, resource: resource, document: document)]
  }

  func dynamicTarget(for key: Context.DynamicTargetKey) -> Schema? {
    storage.dynamicTargets[key]
  }

  var hasBoundReferences: Bool {
    !storage.referenceIDs.isEmpty || !storage.failures.isEmpty
  }

  func target(for url: URL) throws(ValidationIssue) -> Schema {
    if let failure = storage.failures[url] { throw failure }
    guard let id = storage.referenceIDs[url], let target = storage.targets[id] else {
      throw .invalidReference(ReferenceResolverError.unresolvedReference(url).description)
    }
    return target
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
