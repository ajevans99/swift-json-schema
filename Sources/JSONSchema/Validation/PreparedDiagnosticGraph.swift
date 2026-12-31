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
  let documentURL: URL
  let dynamicAnchorInfo: (name: String, baseURI: URL)?
  let keywordNames: [String]
}

/// Immutable, already-rendered locations. Missing keys (e.g. a lookup for an
/// absent sibling annotation) can still be derived from the frozen catalog.
struct PreparedLocations: Sendable {
  let selfLocation: URL?
  private struct Entry: Sendable {
    let key: JSONKey
    let location: URL?
  }

  /// Small schemas need only a handful of locations. Avoid a hash table for
  /// them, while preserving bounded lookup for larger schemas.
  private enum Keywords: Sendable {
    case small([Entry])
    case large([JSONKey: URL?])

    subscript(key: JSONKey) -> URL?? {
      switch self {
      case .small(let entries):
        guard let entry = entries.first(where: { $0.key == key }) else { return nil }
        return .some(entry.location)
      case .large(let locations):
        return locations[key]
      }
    }
  }

  private let keywords: Keywords

  func keyword(named name: String) -> URL?? {
    keywords[JSONKey(name)]
  }

  init(request: PreparedLocationRequest, catalog: ResourceCatalog) {
    let resource = request.baseURI.withoutFragment ?? request.baseURI
    let resourceRoot = catalog.identifiers[resource]?.pointer ?? .init()
    let relative = request.location.relative(toBase: resourceRoot).jsonPointerString
    var components = URLComponents(url: resource, resolvingAgainstBaseURL: true)
    components?.fragment = relative
    selfLocation = components?.url

    func absoluteLocation(for name: String) -> URL? {
      // A resource root deeper than the schema's pointer can only be a
      // pathological alias. Preserve the exact general pointer rule for it.
      if resourceRoot.path.count > request.location.path.count {
        return catalog.absoluteLocation(
          for: request.location.appending(.key(name)),
          relativeTo: request.baseURI
        )
      }
      components?.fragment = relative + "/" + JSONPointer.escapeToken(name)
      return components?.url
    }
    if request.keywordNames.count <= 4 {
      self.keywords = .small(
        request.keywordNames.map { .init(key: JSONKey($0), location: absoluteLocation(for: $0)) }
      )
    } else {
      var locations: [JSONKey: URL?] = [:]
      locations.reserveCapacity(request.keywordNames.count)
      for name in request.keywordNames {
        locations.updateValue(absoluteLocation(for: name), forKey: JSONKey(name))
      }
      self.keywords = .large(locations)
    }
  }
}

/// Preparation binds edges within the source catalog that resolved them.
/// The same URI or dynamic key in a different context can denote another
/// target (notably an independently loaded bundled meta-schema).
struct PreparedDiagnosticBindings: Sendable {
  var referenceIDs: [URL: Int] = [:]
  var failures: [URL: ValidationIssue] = [:]
  var dynamicTargets: [Context.DynamicTargetKey: Schema] = [:]
}

/// Post-preparation resource metadata and statically bound references used
/// by the complete diagnostic evaluator. This is intentionally an admission
/// boundary: uncertified resource and reference graphs still use the legacy
/// evaluator until their identities and scopes can be frozen.
struct PreparedDiagnosticGraph: Sendable {
  /// Preparation-only key; runtime lookup uses the compact node identity.
  private struct ScopeKey: Hashable {
    let resource: URL
    let document: URL
  }

  /// Resolve preparation-only integer IDs at the freeze boundary. One URL lookup
  /// in the source context now retrieves either the target or its deferred issue.
  private final class BoundContext: Sendable {
    let references: [URL: Result<Schema, ValidationIssue>]
    let dynamicTargets: [Context.DynamicTargetKey: Schema]
    let bookends: [URL: String]

    init(
      edges: PreparedDiagnosticBindings,
      targets: [Int: Schema],
      bookends: [URL: String]
    ) {
      var references: [URL: Result<Schema, ValidationIssue>] = [:]
      references.reserveCapacity(edges.referenceIDs.count + edges.failures.count)
      for (url, id) in edges.referenceIDs {
        if let target = targets[id] { references[url] = .success(target) }
      }
      for (url, issue) in edges.failures {
        references[url] = .failure(issue)
      }
      self.references = references
      self.dynamicTargets = edges.dynamicTargets
      self.bookends = bookends
    }

    var hasReferences: Bool { !references.isEmpty }
  }

  /// Most validators have one context. Preserve their simple hot-path
  /// binding lookup rather than paying for a nested context dictionary.
  private enum BoundContexts: Sendable {
    case single(PreparedResourceIdentity, BoundContext)
    case multiple([PreparedResourceIdentity: BoundContext])

    func value(for identity: PreparedResourceIdentity) -> BoundContext? {
      switch self {
      case .single(let id, let value): id == identity ? value : nil
      case .multiple(let values): values[identity]
      }
    }

    var hasReferences: Bool {
      switch self {
      case .single(_, let value): value.hasReferences
      case .multiple(let values): values.values.contains(where: \.hasReferences)
      }
    }
  }

  /// Immutable reference storage keeps the task-local handle one word even
  /// for large plans. It has no mutation API or unchecked Sendable conformance.
  private final class Storage: Sendable {
    let root: Schema
    let catalogs: [PreparedResourceIdentity: ResourceCatalog]
    let bindings: BoundContexts
    let dynamicScopes: [PreparedLocationIdentity: [Context.DynamicScope]]
    let locations: [PreparedLocationIdentity: PreparedLocations]

    init(
      root: Schema,
      catalogs: [PreparedResourceIdentity: ResourceCatalog],
      targets: [Int: Schema],
      bindings: [PreparedResourceIdentity: PreparedDiagnosticBindings],
      dynamicScopes: [PreparedLocationIdentity: [Context.DynamicScope]],
      dynamicBookends: [PreparedResourceIdentity: [URL: String]],
      locations: [PreparedLocationIdentity: PreparedLocations]
    ) {
      self.root = root
      self.catalogs = catalogs
      if bindings.count == 1, let entry = bindings.first {
        self.bindings = .single(
          entry.key,
          .init(
            edges: entry.value,
            targets: targets,
            bookends: dynamicBookends[entry.key] ?? [:]
          )
        )
      } else {
        self.bindings = .multiple(
          Dictionary(
            uniqueKeysWithValues: bindings.map { key, value in
              (key, .init(edges: value, targets: targets, bookends: dynamicBookends[key] ?? [:]))
            }
          )
        )
      }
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
    guard let identity = root.context.preparedResourceIdentity else { return nil }
    self.init(
      root: root,
      targets: targets,
      bindings: [
        identity: .init(
          referenceIDs: referenceIDs,
          failures: failures,
          dynamicTargets: dynamicTargets
        )
      ],
      usesDynamicScopes: usesDynamicScopes
    )
  }

  init?(
    root: Schema,
    targets: [Int: Schema],
    bindings: [PreparedResourceIdentity: PreparedDiagnosticBindings],
    usesDynamicScopes: Bool
  ) {
    let dynamicTargets = bindings.values.flatMap { $0.dynamicTargets.values }
    guard let rootID = root.context.preparedResourceIdentity,
      targets.values.allSatisfy({ $0.context.preparedResourceIdentity != nil }),
      dynamicTargets.allSatisfy({ $0.context.preparedResourceIdentity != nil })
    else { return nil }
    var catalogs: [PreparedResourceIdentity: ResourceCatalog] = [:]
    var locations: [PreparedLocationIdentity: PreparedLocations] = [:]
    var dynamicScopes: [PreparedLocationIdentity: [Context.DynamicScope]] = [:]
    func capture(_ context: Context, id: PreparedResourceIdentity) {
      let (catalog, requests) = context.takeDiagnosticSnapshot()
      catalogs[id] = catalog
      var projected: [ScopeKey: [Context.DynamicScope]] = [:]
      for request in requests {
        locations[request.identity] = PreparedLocations(request: request, catalog: catalog)
        if usesDynamicScopes {
          let resource = request.baseURI.withoutFragment ?? request.documentURL
          let key = ScopeKey(resource: resource, document: request.documentURL)
          var scopes: [Context.DynamicScope]
          if let prior = projected[key] {
            scopes = prior
          } else {
            let resourceScope: Context.DynamicScope = (catalog.dynamicAnchors[resource] ?? [:])
              .mapValues {
                (document: request.documentURL, pointer: $0.pointer, baseURI: $0.baseURI)
              }
            scopes = resourceScope.isEmpty ? [] : [resourceScope]
            projected[key] = scopes
          }
          if let anchor = request.dynamicAnchorInfo {
            scopes.append([
              anchor.name: (
                document: request.documentURL, pointer: request.location, baseURI: anchor.baseURI
              )
            ])
          }
          if !scopes.isEmpty { dynamicScopes[request.identity] = scopes }
        }
      }
    }
    capture(root.context, id: rootID)
    for target in Array(targets.values) + dynamicTargets {
      guard let id = target.context.preparedResourceIdentity else { return nil }
      if catalogs[id] == nil {
        capture(target.context, id: id)
      }
    }
    guard bindings.keys.allSatisfy({ catalogs[$0] != nil }) else { return nil }
    var dynamicBookends: [PreparedResourceIdentity: [URL: String]] = [:]
    if usesDynamicScopes {
      for (identity, binding) in bindings {
        guard let catalog = catalogs[identity] else { return nil }
        for (url, id) in binding.referenceIDs {
          guard let fragment = url.fragment, !fragment.isEmpty, let target = targets[id]
          else { continue }
          let resource =
            (target.schema as? ObjectSchema)?.uri?.withoutFragment
            ?? url.withoutFragment ?? url
          // The legacy resolver checks the SOURCE catalog's dynamic anchors,
          // even if its initial target belongs to another context.
          if catalog.dynamicAnchors[resource]?[fragment] != nil {
            dynamicBookends[identity, default: [:]][url] = fragment
          }
        }
      }
    }
    self.storage = Storage(
      root: root,
      catalogs: catalogs,
      targets: targets,
      bindings: bindings,
      dynamicScopes: dynamicScopes,
      dynamicBookends: dynamicBookends,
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
    return locations.keyword(named: name)
  }

  func selfLocation(for id: PreparedLocationIdentity) -> URL?? {
    guard let locations = storage.locations[id] else { return nil }
    return .some(locations.selfLocation)
  }

  var usesDynamicScopes: Bool { !storage.dynamicScopes.isEmpty }

  func dynamicScopes(for id: PreparedLocationIdentity) -> [Context.DynamicScope]? {
    if let scopes = storage.dynamicScopes[id] { return scopes }
    // A known node with no projected scope is a certified no-op.
    return storage.locations[id] != nil ? [] : nil
  }

  func dynamicBookend(for url: URL, in identity: PreparedResourceIdentity) -> String? {
    storage.bindings.value(for: identity)?.bookends[url]
  }

  func dynamicTarget(
    for key: Context.DynamicTargetKey,
    in identity: PreparedResourceIdentity
  ) -> Schema? {
    storage.bindings.value(for: identity)?.dynamicTargets[key]
  }

  var hasBoundReferences: Bool {
    storage.bindings.hasReferences
  }

  func target(for url: URL, in identity: PreparedResourceIdentity) throws(ValidationIssue) -> Schema
  {
    guard let reference = storage.bindings.value(for: identity)?.references[url]
    else { throw .invalidReference(ReferenceResolverError.unresolvedReference(url).description) }
    return try reference.get()
  }

  /// Walk the actual evaluator's children, not arbitrary JSON values.
  /// Reference-shaped annotations and unreferenced definitions are inert.
  static func isReferenceFree(_ schema: Schema) -> Bool {
    var pending = [schema]
    while let next = pending.popLast() {
      guard let object = next.schema as? ObjectSchema else { continue }
      for step in object.keywordSteps {
        if case .reference = step.invocation { return false }
        pending.append(contentsOf: step.invocation.diagnosticChildren)
      }
    }
    return true
  }
}
