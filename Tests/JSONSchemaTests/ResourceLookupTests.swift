import Foundation
import Testing

@testable import JSONSchema

struct ResourceLookupTests {
  private let source = URL(string: "https://example.com/source")!
  private let target = URL(string: "https://example.com/target")!
  private let missing = URL(string: "https://example.com/missing")!

  @Test func locationLookupDistinguishesMissingIdentifiersAndMissingPhysicalDocuments() throws {
    var catalog = ResourceCatalog()
    #expect(catalog.resourceLocation(for: target) == nil)

    catalog.registerIdentifier(
      target,
      location: .init(document: source, pointer: "/subschema", dialect: .draft7)
    )
    let dangling = try #require(catalog.resourceLocation(for: target))
    #expect(dangling.identifier.document == source)
    #expect(dangling.identifier.pointer == "/subschema")
    #expect(dangling.identifier.dialect == .draft7)
    #expect(dangling.document == nil)

    // The earlier snapshot is independent of a later registration.
    let raw: JSONValue = ["subschema": ["type": "string"]]
    catalog.registerDocument(raw, at: source)
    let found = try #require(catalog.resourceLocation(for: target))
    #expect(found.document?.rawSchema == raw)
    #expect(found.document?.value(at: found.identifier.pointer) == ["type": "string"])
    #expect(dangling.document == nil)
  }

  @Test func initialLookupPreservesPrecedenceAndIdentifierPresenceAcrossSnapshots() throws {
    let context = Context(
      dialect: .draft2020_12,
      remoteSchema: [:],
      formatValidators: [],
      preparesDecisionPlan: false,
      collectsResourceIdentities: true
    )
    let empty = context.initialResourceLookup(for: target)
    guard case .notFound = empty.target else {
      Issue.record("An unregistered resource must remain eligible for fallback")
      return
    }
    #expect(!empty.hasLocalIdentifier)

    let raw: JSONValue = ["child": ["type": "string"], "other": false]
    context.registerDocument(raw, at: source)
    context.registerIdentifier(
      target,
      location: .init(document: source, pointer: "/child", dialect: .draft7)
    )
    let identified = context.initialResourceLookup(for: target)
    guard case .identified(let location) = identified.target else {
      Issue.record("The registered location and physical document must be captured together")
      return
    }
    #expect(identified.hasLocalIdentifier)
    #expect(location.identifier.dialect == .draft7)
    #expect(location.document?.value(at: location.identifier.pointer) == ["type": "string"])

    let cachedSchema = try Schema(rawSchema: false, context: .init(dialect: .draft2020_12))
    context.cacheSchema(cachedSchema, at: target.absoluteString)
    let cached = context.initialResourceLookup(for: target)
    guard case .cached(let schema) = cached.target else {
      Issue.record("The compiled cache must precede registered identifiers")
      return
    }
    #expect(cached.hasLocalIdentifier)
    #expect(!schema.validate(1).isValid)

    // A conflict takes priority over a cache entry as well as a registered location.
    context.registerIdentifier(
      target,
      location: .init(document: source, pointer: "/other", dialect: .draft7)
    )
    let ambiguous = context.initialResourceLookup(for: target)
    guard case .ambiguous = ambiguous.target else {
      Issue.record("A cached schema must not hide an ambiguous resource identity")
      return
    }
    #expect(ambiguous.hasLocalIdentifier)
    #expect(location.document?.value(at: location.identifier.pointer) == ["type": "string"])

    // The URN compatibility path intentionally reads the raw registered location
    // without applying cache priority. It does not publish or compile anything.
    let direct = try #require(context.resourceLocation(for: target))
    #expect(direct.identifier.pointer == "/child")
    #expect(direct.document?.rawSchema == raw)
    #expect(context.schemaCache[target.absoluteString] != nil)
  }

  @Test func cacheEntryAloneDoesNotImplyLocalIdentifier() throws {
    let context = Context(dialect: .draft2020_12)
    let cachedSchema = try Schema(rawSchema: false, context: .init(dialect: .draft2020_12))
    context.cacheSchema(cachedSchema, at: target.absoluteString)
    let snapshot = context.initialResourceLookup(for: target)
    guard case .cached = snapshot.target else {
      Issue.record("A cache-only resource must resolve without a registered location")
      return
    }
    #expect(!snapshot.hasLocalIdentifier)
    #expect(context.resourceLocation(for: target) == nil)
  }

  @Test func anIdentifierWithNoPhysicalDocumentDoesNotFallBackToSuppliedRemote() throws {
    let context = Context(
      dialect: .draft2020_12,
      remoteSchema: [target.absoluteString: true]
    )
    context.registerIdentifier(
      target,
      location: .init(document: missing, pointer: "/child", dialect: .draft2020_12)
    )
    let snapshot = context.initialResourceLookup(for: target)
    guard case .identified(let resource) = snapshot.target else {
      Issue.record("A dangling identifier must not be treated as an unregistered resource")
      return
    }
    #expect(snapshot.hasLocalIdentifier)
    #expect(resource.document == nil)

    let schema = try Schema(
      rawSchema: ["$ref": .string(target.absoluteString)],
      context: context
    )
    let result = schema.validate(1)
    #expect(!result.isValid)
    #expect(result.isEvaluationComplete)
    #expect(
      result.errors?.first?.message
        == "Invalid reference: Unable to resolve $ref '\(target.absoluteString)'"
    )
    #expect(context.schemaCache[target.absoluteString] == nil)
  }

  @Test func bundledMetaSchemaRetainsPrecedenceOverAmbiguousLocalIdentityAndCache() throws {
    let meta = URL(string: "https://json-schema.org/draft/2020-12/schema")!
    let context = Context(
      dialect: .draft2020_12,
      remoteSchema: [:],
      formatValidators: [],
      preparesDecisionPlan: false,
      collectsResourceIdentities: true
    )
    context.registerDocument(["first": false, "second": true], at: source)
    context.registerIdentifier(
      meta,
      location: .init(document: source, pointer: "/first", dialect: .draft2020_12)
    )
    context.registerIdentifier(
      meta,
      location: .init(document: source, pointer: "/second", dialect: .draft2020_12)
    )
    let cached = try Schema(rawSchema: false, context: .init(dialect: .draft2020_12))
    context.cacheSchema(cached, at: meta.absoluteString)

    let resolver = ReferenceResolver(
      context: context,
      referenceURI: meta.absoluteString,
      location: .init(),
      baseURI: source
    )
    let resolved = try resolver.resolveSchema(isDynamic: false)
    #expect(resolved.context !== context)
    #expect(resolved.validate(["type": "string"]).isValid)
  }

  @Test func draft7SelfMetaSchemaUsesItsRegisteredLocalResource() throws {
    let meta = URL(string: "http://json-schema.org/draft-07/schema")!
    let context = Context(dialect: .draft7)
    context.registerDocument(false, at: source)
    context.registerIdentifier(
      meta,
      location: .init(document: source, pointer: .init(), dialect: .draft7)
    )
    let cached = try Schema(rawSchema: false, context: .init(dialect: .draft7))
    context.cacheSchema(cached, at: meta.absoluteString)

    let resolver = ReferenceResolver(
      context: context,
      referenceURI: meta.absoluteString,
      location: .init(),
      baseURI: source
    )
    let resolved = try resolver.resolveSchema(isDynamic: false)
    #expect(resolved.rawSchema == false)
    #expect(!resolved.validate(["type": "string"]).isValid)
  }
}
