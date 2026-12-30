import Foundation

/// Document and resource identities discovered during schema preparation.
/// A value snapshot contains raw JSON and location metadata only: it cannot
/// retain compiled schemas, contexts, reference resolvers, or their caches.
///
/// Context still synchronizes catalog access for legacy on-demand registration.
/// Separating it from the compiled-target caches is a step toward a frozen
/// resource graph, not a claim that all reference evaluation is immutable yet.
struct ResourceCatalog: Sendable {
  /// Identifies the physical document, pointer and effective dialect of a resource.
  struct IdentifierLocation: Sendable {
    let document: URL
    let pointer: JSONPointer
    let dialect: Dialect
  }

  /// A location and its physical document from the same metadata snapshot.
  /// Keep a missing document distinct from an identifier not being registered;
  /// only the latter permits ordinary remote-schema fallback.
  struct ResourceLocation: Sendable {
    let identifier: IdentifierLocation
    let document: SchemaDocument?
  }

  private(set) var rootRawSchema: JSONValue?
  private(set) var identifiers: [URL: IdentifierLocation] = [:]
  /// Populated only while explicit Validator preparation records supplied resources.
  private(set) var ambiguousResourceURLs: Set<URL> = []
  private var isCollectingResourceIdentities: Bool
  private(set) var documents: [URL: SchemaDocument] = [:]
  private(set) var anchors: [URL: JSONPointer] = [:]
  private(set) var dynamicAnchors: [URL: [String: (pointer: JSONPointer, baseURI: URL)]] = [:]
  /// Increments only for a new dynamic anchor, invalidating memoized resource scopes.
  private(set) var dynamicAnchorVersion = 0

  init(collectsResourceIdentities: Bool = false) {
    self.isCollectingResourceIdentities = collectsResourceIdentities
  }

  /// Returns whether this is the first registered document. Its raw value remains
  /// available for legacy context operations, independently of resource dialect.
  @discardableResult
  mutating func registerDocument(_ rawSchema: JSONValue, at url: URL) -> Bool {
    let isFirst = rootRawSchema == nil
    if isFirst { rootRawSchema = rawSchema }
    if documents[url] == nil {
      documents[url] = SchemaDocument(url: url, rawSchema: rawSchema)
    }
    return isFirst
  }

  mutating func registerIdentifier(_ url: URL, location: IdentifierLocation) {
    let resourceURL = url.withoutFragment ?? url
    if let previous = identifiers[url] {
      if isCollectingResourceIdentities,
        !Self.samePhysicalResource(
          previous,
          documents: documents,
          location,
          otherDocuments: documents
        )
      {
        ambiguousResourceURLs.insert(url)
      }
      return
    }
    identifiers[url] = location
    if documents[resourceURL] == nil, let document = documents[location.document] {
      documents[resourceURL] = SchemaDocument(
        url: resourceURL,
        rawSchema: document.rawSchema
      )
    }
  }

  mutating func registerAnchor(_ url: URL, at location: JSONPointer) {
    if anchors[url] == nil { anchors[url] = location }
  }

  mutating func registerDynamicAnchor(_ name: String, at location: JSONPointer, baseURI: URL) {
    let document = baseURI.withoutFragment ?? baseURI
    if dynamicAnchors[document]?[name] == nil {
      dynamicAnchors[document, default: [:]][name] = (location, baseURI)
      dynamicAnchorVersion += 1
    }
  }

  /// Looks up location metadata without making either ambiguity or cache
  /// policy decisions. Pointer traversal belongs to the caller, outside locks.
  func resourceLocation(for url: URL) -> ResourceLocation? {
    guard let identifier = identifiers[url] else { return nil }
    return ResourceLocation(identifier: identifier, document: documents[identifier.document])
  }

  /// Render absolute locations only against this immutable resource metadata.
  func absoluteLocation(for pointer: JSONPointer, relativeTo baseURI: URL) -> URL? {
    let resource = baseURI.withoutFragment ?? baseURI
    let resourceRoot = pointer.isRoot ? .init() : identifiers[resource]?.pointer ?? .init()
    return pointer.relative(toBase: resourceRoot).absoluteLocation(relativeTo: resource)
  }

  func isAmbiguousResource(_ url: URL) -> Bool {
    ambiguousResourceURLs.contains(url)
  }

  /// Reserve the physical retrieval URIs before compiling any supplied document.
  /// The root raw schema remains the caller's root, not a supplied resource.
  mutating func reserveSuppliedDocuments(_ supplied: [(URL, JSONValue)]) {
    for (url, raw) in supplied {
      if let previous = documents[url] {
        if previous.rawSchema != raw { ambiguousResourceURLs.insert(url) }
      } else {
        documents[url] = SchemaDocument(url: url, rawSchema: raw)
      }
    }
  }

  /// Merge only metadata discovered in an independently compiled document. Do not
  /// import its root identity or collection flag, keeping preparation owned by
  /// the caller's catalog and not the transient context.
  mutating func merge(_ discovered: ResourceCatalog) {
    for (documentURL, document) in discovered.documents {
      if let previous = documents[documentURL] {
        // Alias entries carry the whole document. Two different raw
        // documents cannot share that URI without an ambiguous pointer base.
        if previous.rawSchema != document.rawSchema {
          ambiguousResourceURLs.insert(documentURL)
        }
      } else {
        documents[documentURL] = document
      }
    }

    ambiguousResourceURLs.formUnion(discovered.ambiguousResourceURLs)
    for (resourceURL, identifier) in discovered.identifiers {
      if let previous = identifiers[resourceURL] {
        if !Self.samePhysicalResource(
          previous,
          documents: documents,
          identifier,
          otherDocuments: discovered.documents
        ) {
          ambiguousResourceURLs.insert(resourceURL)
        }
      } else {
        identifiers[resourceURL] = identifier
      }
    }

    for (anchorURL, pointer) in discovered.anchors where anchors[anchorURL] == nil {
      anchors[anchorURL] = pointer
    }
    for (resourceURL, anchors) in discovered.dynamicAnchors {
      for (name, anchor) in anchors where dynamicAnchors[resourceURL]?[name] == nil {
        dynamicAnchors[resourceURL, default: [:]][name] = anchor
        dynamicAnchorVersion += 1
      }
    }
  }

  mutating func finishCollectingResourceIdentities() {
    // Legacy on-demand registration resumes its established first-wins
    // behavior; ambiguities already found during preparation are preserved.
    isCollectingResourceIdentities = false
    guard !ambiguousResourceURLs.isEmpty else { return }

    // An identifier whose physical pointer base is ambiguous must also fail
    // closed. Propagate through nested aliases with a finite worklist, independent
    // of dictionary traversal order.
    var dependents: [URL: [URL]] = [:]
    for (resourceURL, identifier) in identifiers {
      dependents[identifier.document, default: []].append(resourceURL)
    }
    var pending = Array(ambiguousResourceURLs)
    while let url = pending.popLast() {
      for dependent in dependents[url] ?? []
      where ambiguousResourceURLs.insert(dependent).inserted {
        pending.append(dependent)
      }
    }
  }

  /// A cheap discovery hint; the compiler decides whether a candidate $id is
  /// actually in a schema position, rather than an instance or unknown keyword.
  static func containsResourceIdentifier(_ raw: JSONValue) -> Bool {
    var pending = [raw]
    while let value = pending.popLast() {
      if let object = value.object {
        if object["$id"]?.string != nil { return true }
        pending.append(contentsOf: object.values)
      } else if let array = value.array {
        pending.append(contentsOf: array)
      }
    }
    return false
  }

  private static func samePhysicalResource(
    _ lhs: IdentifierLocation,
    documents: [URL: SchemaDocument],
    _ rhs: IdentifierLocation,
    otherDocuments: [URL: SchemaDocument]
  ) -> Bool {
    guard lhs.pointer == rhs.pointer, lhs.dialect == rhs.dialect else { return false }
    guard let left = documents[lhs.document], let right = otherDocuments[rhs.document] else {
      return false
    }
    return left.rawSchema == right.rawSchema
  }
}
