import Foundation
import Testing

@testable import JSONSchema

struct ResourceCatalogTests {
  private let root = URL(string: "https://example.com/root")!
  private let retrieval = URL(string: "https://example.com/retrieval")!
  private let alias = URL(string: "https://example.com/alias")!
  private let canonical = URL(string: "https://example.com/canonical")!
  private let child = URL(string: "https://example.com/child")!
  private let grandchild = URL(string: "https://example.com/grandchild")!
  private let unrelated = URL(string: "https://example.com/unrelated")!

  private func location(
    _ document: URL,
    _ pointer: JSONPointer = .init(),
    dialect: Dialect = .draft2020_12
  ) -> ResourceCatalog.IdentifierLocation {
    .init(document: document, pointer: pointer, dialect: dialect)
  }

  @Test func metadataSnapshotHasIndependentValueSemantics() {
    var catalog = ResourceCatalog(collectsResourceIdentities: true)
    let document: JSONValue = ["type": "string"]
    let first = catalog.registerDocument(document, at: root)
    let second = catalog.registerDocument(["type": "number"], at: retrieval)
    #expect(first)
    #expect(!second)
    catalog.registerIdentifier(canonical, location: location(root))
    let snapshot = catalog

    catalog.registerAnchor(URL(string: canonical.absoluteString + "#item")!, at: "/item")
    catalog.registerDynamicAnchor("recursive", at: "/recursive", baseURI: canonical)
    catalog.registerIdentifier(child, location: location(canonical, "/child"))

    #expect(snapshot.rootRawSchema == document)
    #expect(snapshot.documents[canonical]?.rawSchema == document)
    #expect(snapshot.identifiers[child] == nil)
    #expect(snapshot.dynamicAnchors.isEmpty)
    #expect(snapshot.anchors.isEmpty)
    #expect(snapshot.dynamicAnchorVersion == 0)

    #expect(catalog.identifiers[child]?.pointer == "/child")
    #expect(catalog.dynamicAnchors[canonical]?["recursive"]?.pointer == "/recursive")
    #expect(catalog.dynamicAnchorVersion == 1)
  }

  @Test func duplicatesRequireTheSamePointerDialectAndPhysicalDocument() {
    let document: JSONValue = [
      "$defs": ["first": ["type": "string"], "second": ["type": "string"]]
    ]

    // Repeated registration of the very same physical resource is harmless.
    var same = ResourceCatalog(collectsResourceIdentities: true)
    same.registerDocument(document, at: retrieval)
    same.registerDocument(document, at: alias)
    same.registerIdentifier(canonical, location: location(retrieval, "/$defs/first"))
    same.registerIdentifier(canonical, location: location(alias, "/$defs/first"))
    #expect(!same.isAmbiguousResource(canonical))

    var differentPointer = same
    differentPointer.registerIdentifier(canonical, location: location(alias, "/$defs/second"))
    #expect(differentPointer.isAmbiguousResource(canonical))

    var differentDialect = same
    differentDialect.registerIdentifier(
      canonical,
      location: location(alias, "/$defs/first", dialect: .draft7)
    )
    #expect(differentDialect.isAmbiguousResource(canonical))

    var differentDocument = same
    differentDocument.registerDocument(
      ["$defs": ["first": ["type": "string"]], "description": "different enclosing document"],
      at: unrelated
    )
    differentDocument.registerIdentifier(canonical, location: location(unrelated, "/$defs/first"))
    #expect(differentDocument.isAmbiguousResource(canonical))
    #expect(!same.isAmbiguousResource(canonical))
  }

  @Test func endingIdentityCollectionPreservesLegacyFirstWinsAndExistingConflicts() {
    let raw: JSONValue = ["type": "string"]
    var catalog = ResourceCatalog(collectsResourceIdentities: true)
    catalog.registerDocument(raw, at: retrieval)
    catalog.registerIdentifier(canonical, location: location(retrieval))
    catalog.registerIdentifier(canonical, location: location(retrieval, "/different"))
    catalog.registerIdentifier(child, location: location(retrieval))
    catalog.finishCollectingResourceIdentities()

    // Previously found conflicts survive. Lazy registration still keeps first location.
    catalog.registerIdentifier(child, location: location(retrieval, "/later"))
    #expect(catalog.isAmbiguousResource(canonical))
    #expect(!catalog.isAmbiguousResource(child))
    #expect(catalog.identifiers[child]?.pointer == .init())
  }

  @Test(arguments: [false, true])
  func ambiguityPropagatesThroughPointerBasesRegardlessOfRegistrationOrder(reverse: Bool) {
    let raw: JSONValue = [
      "$defs": ["child": ["$defs": ["grandchild": ["type": "string"]]]]
    ]
    let other: JSONValue = ["type": "integer"]
    var catalog = ResourceCatalog(collectsResourceIdentities: true)
    catalog.registerDocument(["const": "root"], at: root)
    catalog.reserveSuppliedDocuments([
      (retrieval, raw), (canonical, raw), (child, raw), (unrelated, other),
    ])
    let entries = [
      (canonical, location(retrieval)),
      (child, location(canonical, "/$defs/child")),
      (grandchild, location(child, "/$defs/child/$defs/grandchild")),
      (unrelated, location(unrelated)),
    ]
    for (resource, identifier) in reverse ? Array(entries.reversed()) : entries {
      catalog.registerIdentifier(resource, location: identifier)
    }

    // A transient alias discovers a conflicting physical retrieval URI.
    var discovered = ResourceCatalog(collectsResourceIdentities: true)
    discovered.registerDocument(other, at: alias)
    discovered.registerIdentifier(retrieval, location: location(alias))
    catalog.merge(discovered)
    catalog.finishCollectingResourceIdentities()
    #expect(catalog.ambiguousResourceURLs == Set([retrieval, canonical, child, grandchild]))
    #expect(!catalog.isAmbiguousResource(unrelated))
    #expect(catalog.rootRawSchema == ["const": "root"])
    #expect(catalog.documents[retrieval]?.rawSchema == raw)
  }

  @Test func mergingIdenticalAliasesPreservesReceiverRootAndDynamicAnchorVersion() {
    let document: JSONValue = ["$defs": ["item": ["type": "string"]]]
    var catalog = ResourceCatalog()
    catalog.registerDocument(["const": "root"], at: root)
    catalog.registerDocument(document, at: retrieval)
    catalog.registerIdentifier(canonical, location: location(retrieval))
    let anchor = URL(string: canonical.absoluteString + "#item")!
    catalog.registerAnchor(anchor, at: "/old")
    catalog.registerDynamicAnchor("old", at: "/old", baseURI: canonical)

    var discovered = ResourceCatalog(collectsResourceIdentities: true)
    discovered.registerDocument(document, at: alias)
    discovered.registerIdentifier(canonical, location: location(alias))
    discovered.registerAnchor(anchor, at: "/different")
    discovered.registerDynamicAnchor("old", at: "/different", baseURI: canonical)
    discovered.registerDynamicAnchor("new", at: "/new", baseURI: canonical)
    catalog.merge(discovered)
    catalog.merge(discovered)

    #expect(!catalog.isAmbiguousResource(canonical))
    #expect(catalog.rootRawSchema == ["const": "root"])
    #expect(catalog.documents[alias]?.rawSchema == document)
    #expect(catalog.anchors[anchor] == "/old")
    #expect(catalog.dynamicAnchors[canonical]?["old"]?.pointer == "/old")
    #expect(catalog.dynamicAnchors[canonical]?["new"]?.pointer == "/new")
    #expect(catalog.dynamicAnchorVersion == 2)

    // A transient collector never turns on collecting in its legacy receiver.
    catalog.registerIdentifier(canonical, location: location(alias, "/different"))
    #expect(!catalog.isAmbiguousResource(canonical))
  }

  @Test func discoveredConflictsAreSnapshotMetadataNotCacheState() {
    let document: JSONValue = ["type": "string"]
    var catalog = ResourceCatalog(collectsResourceIdentities: true)
    catalog.registerDocument(["const": "root"], at: root)

    var transient = ResourceCatalog(collectsResourceIdentities: true)
    transient.registerDocument(document, at: alias)
    transient.registerIdentifier(canonical, location: location(alias))
    transient.registerIdentifier(canonical, location: location(alias, "/elsewhere"))
    catalog.merge(transient)

    #expect(catalog.isAmbiguousResource(canonical))
    #expect(catalog.rootRawSchema == ["const": "root"])
    #expect(catalog.documents[alias]?.rawSchema == document)
    #expect(catalog.identifiers[canonical]?.pointer == .init())
  }
}
