import Foundation

/// Reusable schema definitions, reference caches, and validation configuration.
///
/// Dynamic scopes are local to each evaluation, not shared by concurrent callers.
public final class Context: Sendable {
  var dialect: Dialect {
    get { registry.read { $0.dialect } }
    set { registry.withLock { $0.dialect = newValue } }
  }

  var rootRawSchema: JSONValue? {
    registry.read { $0.rootRawSchema }
  }

  /// Identifies where a `$id` lives: which document and what JSON pointer inside it.
  struct IdentifierLocation: Sendable {
    let document: URL
    let pointer: JSONPointer
  }

  var identifierRegistry: [URL: IdentifierLocation] {
    registry.read { $0.identifiers }
  }

  /// Cache of every raw schema document we've loaded, keyed by canonical document URL.
  var documentCache: [URL: SchemaDocument] {
    registry.read { $0.documents }
  }

  /// The `$dynamicAnchor`s of each schema resource.
  var documentDynamicAnchors: [URL: ResourceAnchors] {
    registry.read { $0.dynamicAnchors }
  }

  /// The `$dynamicAnchor`s of a schema resource, and the version that they are from.
  func dynamicAnchors(of resource: URL) -> (version: Int, anchors: ResourceAnchors?) {
    registry.read { ($0.dynamicAnchorVersion, $0.dynamicAnchors[resource]) }
  }

  private var lockedRemoteSchemaStorage: LockIsolated<[String: JSONValue]> { storage.remotes }
  var remoteSchemaStorage: [String: JSONValue] {
    get { lockedRemoteSchemaStorage.read { $0 } }
    set { lockedRemoteSchemaStorage.withLock { $0 = newValue } }
  }

  var schemaCache: [String: Schema] {
    registry.read { $0.schemas }
  }

  var anchors: [URL: JSONPointer] {
    registry.read { $0.anchors }
  }

  /// Whether the name of an anchor could be mistaken for a pointer.
  var hasPointerLikeAnchors: Bool {
    registry.read { $0.hasPointerLikeAnchors }
  }

  /// How many documents, identifiers and anchors references can find. They are only ever added.
  var declarationCount: Int {
    registry.read {
      $0.documents.count + $0.identifiers.count + $0.anchors.count + $0.dynamicAnchorVersion
    }
  }

  var dynamicAnchorVersion: Int {
    registry.read { $0.dynamicAnchorVersion }
  }

  /// Whether any schema of the context contains a reference.
  var hasReferences: Bool {
    registry.read { $0.hasReferences }
  }

  /// Validators used when the ``Keywords.Format`` keyword is present.
  var formatValidators: [String: any FormatValidator] { storage.formats }

  /// Whether evaluating the same schema and instance again is certain to have the same result.
  var hasOnlyDefaultFormatValidators: Bool { storage.hasOnlyDefaultFormats }

  /// Identifies a schema compiled for a dynamic anchor found in a dynamic scope.
  struct DynamicTargetKey: Hashable, Sendable {
    let document: URL
    let pointer: JSONPointer
    let baseURI: URL
  }

  private struct Registry: Sendable {
    var dialect: Dialect
    var rootRawSchema: JSONValue?
    var identifiers: [URL: IdentifierLocation] = [:]
    var documents: [URL: SchemaDocument] = [:]
    var dynamicAnchors: [URL: ResourceAnchors] = [:]
    /// Increments whenever a dynamic anchor is registered.
    var dynamicAnchorVersion = 0
    var schemas: [String: Schema] = [:]
    var referenceTargets: [URL: Schema] = [:]
    var dynamicTargets: [DynamicTargetKey: Schema] = [:]
    /// Targets that were part of a compiled document.
    var compiledTargets: [ObjectIdentifier: CompiledSchema] = [:]
    var anchors: [URL: JSONPointer] = [:]
    var hasPointerLikeAnchors = false
    var hasReferences = false
  }

  /// Public schemas retain storage. Cached compiled graphs borrow it, so storage
  /// can own those graphs without a back edge. Every escaping reference target
  /// is promoted to an owning context before it is returned.
  private final class Storage: Sendable {
    let registry: LockIsolated<Registry>
    let remotes: LockIsolated<[String: JSONValue]>
    let formats: [String: any FormatValidator]
    let hasOnlyDefaultFormats: Bool

    init(dialect: Dialect, remotes: [String: JSONValue], formats: [any FormatValidator]) {
      self.registry = LockIsolated(Registry(dialect: dialect))
      self.remotes = LockIsolated(remotes)
      self.formats = Dictionary(uniqueKeysWithValues: formats.map { ($0.formatName, $0) })
      self.hasOnlyDefaultFormats = formats.allSatisfy(DefaultFormatValidators.include)
    }
  }

  private let retainedStorage: Storage?
  private unowned let storage: Storage
  /// Identifies the storage without having to check that it's still alive.
  private let storageIdentifier: ObjectIdentifier
  private var registry: LockIsolated<Registry> { storage.registry }

  private init(storage: Storage, retaining: Bool) {
    self.storage = storage
    self.storageIdentifier = ObjectIdentifier(storage)
    self.retainedStorage = retaining ? storage : nil
  }

  func borrowing() -> Context {
    retainedStorage == nil ? self : Context(storage: storage, retaining: false)
  }

  func retaining() -> Context {
    retainedStorage != nil ? self : Context(storage: storage, retaining: true)
  }

  func sharesStorage(with other: Context) -> Bool {
    storageIdentifier == other.storageIdentifier
  }

  /// The dialect whose bundled metaschema references to a URL lead to. That is loaded separately,
  /// even for references inside a copy of it, unless it refers to itself.
  func bundledMetaSchema(at url: URL) -> Dialect? {
    guard let dialect = Dialect(uri: url.absoluteString) else { return nil }
    let isLocal = dialect.metaSchemaReferencesItself && identifierRegistry[url] != nil
    return isLocal ? nil : dialect
  }

  /// Whether references inside a compiled document that are only pointers lead into it. They don't
  /// if something else had its URL first.
  func identifies(_ root: CompiledSchema, in document: SchemaDocument) -> Bool {
    let url = root.resource.url
    let address = url.absoluteString
    guard address.hasPrefix("http"), bundledMetaSchema(at: url) == nil else { return false }
    return registry.read {
      guard let location = $0.identifiers[url] else { return false }
      return location.pointer.isRoot && $0.documents[location.document] === document
        && location.document == root.base.uri
        && $0.schemas[address] == nil && !$0.hasPointerLikeAnchors
    }
  }

  func referenceTarget(for key: URL) -> Schema? {
    registry.read { $0.referenceTargets[key] }
  }

  /// Caches the target of a reference and returns the cached one, which is the first.
  ///
  /// Keywords refer to cached targets without retaining them, so they must never be replaced.
  func cacheReferenceTarget(_ schema: Schema, for key: URL) -> Schema {
    let candidate = schema.cached(in: self)
    return registry.withLock {
      if let existing = $0.referenceTargets[key] { return existing }
      $0.referenceTargets[key] = candidate
      return candidate
    }
  }

  /// Keeps the target of a reference alive as long as the storage.
  func retainReferenceTarget(_ schema: CompiledSchema) {
    registry.withLock { $0.compiledTargets[ObjectIdentifier(schema)] = schema }
  }

  func dynamicTarget(for key: DynamicTargetKey) -> Schema? {
    registry.read { $0.dynamicTargets[key] }
  }

  /// Caches the target of a dynamic anchor and returns the cached one, which is the first.
  func cacheDynamicTarget(_ schema: Schema, for key: DynamicTargetKey) -> Schema {
    let candidate = schema.cached(in: self)
    return registry.withLock {
      if let existing = $0.dynamicTargets[key] { return existing }
      $0.dynamicTargets[key] = candidate
      return candidate
    }
  }

  /// Registers a document and returns it, or `nil` if there already is one with its URL.
  ///
  /// The first registered document is the root, and its `$schema` selects the context's dialect.
  func registerDocument(
    _ rawSchema: JSONValue,
    at url: URL,
    declaredDialect: Dialect? = nil
  ) -> SchemaDocument? {
    registry.withLock {
      if $0.rootRawSchema == nil {
        $0.rootRawSchema = rawSchema
        if let declaredDialect { $0.dialect = declaredDialect }
      }
      guard $0.documents[url] == nil else { return nil }
      let document = SchemaDocument(rawSchema: rawSchema)
      $0.documents[url] = document
      return document
    }
  }

  func registerIdentifier(_ url: URL, location: IdentifierLocation) {
    let resourceURL = url.withoutFragment ?? url
    registry.withLock {
      guard $0.identifiers[url] == nil else { return }
      $0.identifiers[url] = location
      if $0.documents[resourceURL] == nil {
        $0.documents[resourceURL] = $0.documents[location.document]
      }
    }
  }

  func registerAnchor(_ url: URL, named name: String, at location: JSONPointer) {
    registry.withLock {
      if $0.anchors[url] == nil { $0.anchors[url] = location }
      if name.isEmpty || name.hasPrefix("/") { $0.hasPointerLikeAnchors = true }
    }
  }

  func registerReference() {
    registry.withLock { $0.hasReferences = true }
  }

  func registerDynamicAnchor(_ name: String, at location: JSONPointer, baseURI: URL) {
    let document = baseURI.withoutFragment ?? baseURI
    registry.withLock {
      let anchors = $0.dynamicAnchors[document] ?? ResourceAnchors()
      guard anchors[name, version: $0.dynamicAnchorVersion] == nil else { return }
      $0.dynamicAnchorVersion += 1
      let anchor = ResourceAnchor(
        pointer: location,
        baseURI: baseURI,
        version: $0.dynamicAnchorVersion
      )
      $0.dynamicAnchors[document] = anchors.adding(anchor, named: name)
    }
  }

  func cacheSchema(_ schema: Schema, at uri: String) {
    let cached = schema.cached(in: self)
    registry.withLock { $0.schemas[uri] = cached }
  }

  public init(
    dialect: Dialect,
    remoteSchema: [String: JSONValue] = [:],
    formatValidators: [any FormatValidator] = []
  ) {
    let storage = Storage(dialect: dialect, remotes: remoteSchema, formats: formatValidators)
    self.storage = storage
    self.storageIdentifier = ObjectIdentifier(storage)
    self.retainedStorage = storage
  }

  /// Whether there are no remote schemas or format validators, and the dialect is the usual one.
  package var isDefault: Bool {
    formatValidators.isEmpty && lockedRemoteSchemaStorage.read { $0.isEmpty }
      && dialect == .draft2020_12
  }

  package func independentContext() -> Context {
    Context(
      dialect: dialect,
      remoteSchema: remoteSchemaStorage,
      formatValidators: Array(formatValidators.values)
    )
  }

  package var hasStandardProjectionVocabulary: Bool {
    guard let vocabulary = remoteSchemaStorage[dialect.rawValue]?.object?["$vocabulary"] else {
      return true
    }
    guard let entries = vocabulary.object else { return false }
    return Set(entries.keys.map(\.rawValue)) == dialect.supportedVocabularies
      && entries.values.allSatisfy { $0.boolean != nil }
  }
}
