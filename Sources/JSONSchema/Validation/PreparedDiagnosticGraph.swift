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

  private struct BoundContext: Sendable {
    let edges: PreparedDiagnosticBindings
    let bookends: [URL: String]

    var hasReferences: Bool { !edges.referenceIDs.isEmpty || !edges.failures.isEmpty }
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
    let targets: [Int: Schema]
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
      self.targets = targets
      if bindings.count == 1, let entry = bindings.first {
        self.bindings = .single(
          entry.key,
          .init(
            edges: entry.value,
            bookends: dynamicBookends[entry.key] ?? [:]
          )
        )
      } else {
        self.bindings = .multiple(
          Dictionary(
            uniqueKeysWithValues: bindings.map { key, value in
              (key, .init(edges: value, bookends: dynamicBookends[key] ?? [:]))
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
    return locations.keywords[JSONKey(name)]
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
    storage.bindings.value(for: identity)?.edges.dynamicTargets[key]
  }

  var hasBoundReferences: Bool {
    storage.bindings.hasReferences
  }

  func target(for url: URL, in identity: PreparedResourceIdentity) throws(ValidationIssue) -> Schema
  {
    let binding = storage.bindings.value(for: identity)
    if let failure = binding?.edges.failures[url] { throw failure }
    guard let id = binding?.edges.referenceIDs[url], let target = storage.targets[id]
    else { throw .invalidReference(ReferenceResolverError.unresolvedReference(url).description) }
    return target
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
