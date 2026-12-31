import Foundation

/// Reusable schema definitions, reference caches, and validation configuration.
///
/// Dynamic scopes are local to each evaluation, not shared by concurrent callers.
public final class Context: Sendable {
  /// The dialect belongs to this resource view, not the shared document registry.
  /// Child resources may select a different dialect without changing their siblings.
  let dialect: Dialect
  private let defaultDialect: Dialect

  func scoped(to dialect: Dialect, establishingDefault: Bool = false) -> Context {
    let defaultDialect = establishingDefault ? dialect : self.defaultDialect
    guard self.dialect != dialect || self.defaultDialect != defaultDialect else { return self }
    return Context(
      storage: storage,
      retaining: retainedStorage != nil,
      dialect: dialect,
      defaultDialect: defaultDialect
    )
  }

  func independentDocumentScope() -> Context {
    scoped(to: defaultDialect)
  }

  var rootRawSchema: JSONValue? {
    registry.read { $0.catalog.rootRawSchema }
  }

  typealias IdentifierLocation = ResourceCatalog.IdentifierLocation

  var identifierRegistry: [URL: IdentifierLocation] {
    registry.read { $0.catalog.identifiers }
  }

  /// Cache of every raw schema document we've loaded, keyed by canonical document URL.
  var documentCache: [URL: SchemaDocument] {
    registry.read { $0.catalog.documents }
  }

  /// Per-document map of `$dynamicAnchor` names to their location and base URI.
  var documentDynamicAnchors: [URL: [String: (pointer: JSONPointer, baseURI: URL)]] {
    registry.read { $0.catalog.dynamicAnchors }
  }

  var remoteSchemaStorage: [String: JSONValue] {
    get { storage.remotes.value }
    set { storage.remotes.replaceLegacyValue(newValue) }
  }

  var schemaCache: [String: Schema] {
    registry.read { $0.schemas }
  }

  var anchors: [URL: JSONPointer] {
    registry.read { $0.catalog.anchors }
  }

  var dynamicAnchorVersion: Int {
    registry.read { $0.catalog.dynamicAnchorVersion }
  }

  typealias DynamicScope = [String: (document: URL, pointer: JSONPointer, baseURI: URL)]

  /// An immutable frame shares its parent instead of copying the accumulated scope prefix.
  final class DynamicScopeFrame: Sendable {
    let context: ObjectIdentifier
    let scopes: [DynamicScope]
    let parent: DynamicScopeFrame?
    /// Present only for admitted frozen evaluation frames; first visible
    /// anchor wins and repeated shadowed names require no new frame.
    let effective: DynamicScope?

    init(
      context: ObjectIdentifier,
      scopes: [DynamicScope],
      parent: DynamicScopeFrame?,
      effective: DynamicScope? = nil
    ) {
      self.context = context
      self.scopes = scopes
      self.parent = parent
      self.effective = effective
    }
  }

  @TaskLocal static var evaluationScope: DynamicScopeFrame?
  @TaskLocal private static var vocabularyScopes: [ObjectIdentifier: Set<String>] = [:]

  /// A reference being followed, linked to the references that led to it.
  final class ReferenceFrame: Sendable {
    let target: Schema
    let instanceLocation: JSONPointer
    let scope: DynamicScopeFrame?
    let parent: ReferenceFrame?

    init(
      target: Schema,
      instanceLocation: JSONPointer,
      scope: DynamicScopeFrame?,
      parent: ReferenceFrame?
    ) {
      self.target = target
      self.instanceLocation = instanceLocation
      self.scope = scope
      self.parent = parent
    }
  }

  @TaskLocal private static var activeReference: ReferenceFrame?

  // Only immutable values are bound to this synchronous evaluation. The
  // identity check prevents a nested legacy or unrelated validator call from
  // borrowing a catalog that does not belong to its resource graph.
  @TaskLocal static var preparedDiagnostics: PreparedDiagnosticGraph?

  let preparedResourceIdentity: PreparedResourceIdentity?

  var frozenDiagnosticCatalog: ResourceCatalog? {
    guard let graph = Self.preparedDiagnostics, let identity = preparedResourceIdentity
    else { return nil }
    return graph.catalog(for: identity)
  }

  var isFrozenDiagnosticEvaluation: Bool {
    guard let graph = Self.preparedDiagnostics, let identity = preparedResourceIdentity
    else { return false }
    return graph.contains(identity)
  }

  var frozenGraphUsesDynamicScopes: Bool {
    Self.preparedDiagnostics?.usesDynamicScopes == true
  }

  func frozenDynamicBookend(for url: URL) -> String? {
    guard let identity = preparedResourceIdentity else { return nil }
    return Self.preparedDiagnostics?.dynamicBookend(for: url, in: identity)
  }

  func frozenDynamicTarget(for key: DynamicTargetKey) -> Schema? {
    guard let identity = preparedResourceIdentity else { return nil }
    return Self.preparedDiagnostics?.dynamicTarget(for: key, in: identity)
  }

  func frozenReference(for url: URL) throws(ValidationIssue) -> Schema {
    guard let graph = Self.preparedDiagnostics, let identity = preparedResourceIdentity else {
      throw .invalidReference(ReferenceResolverError.unresolvedReference(url).description)
    }
    return try graph.target(for: url, in: identity)
  }

  @TaskLocal private static var indexingDefinitions = false

  var preparesDiagnosticLocations: Bool {
    storage.preparesDiagnosticLocations && !Self.indexingDefinitions
  }

  /// An isolated binder's schemas never escape unless the immutable graph
  /// is admitted. They need no per-node legacy memoization storage.
  var isIsolatedDiagnosticPreparation: Bool {
    storage.preparesDiagnosticLocations && !storage.preparesDecisionPlan
  }

  /// Indexing a definition constructs a temporary schema just to discover its
  /// resource declarations. Its diagnostic locations must not be retained;
  /// a referenced definition receives its own locations when bound.
  func whileIndexingDefinitions<Result>(_ operation: () -> Result) -> Result {
    guard preparesDiagnosticLocations else { return operation() }
    return Self.$indexingDefinitions.withValue(true, operation: operation)
  }

  func registerDiagnosticLocations(
    cache: SchemaCache,
    location: JSONPointer,
    baseURI: URL,
    documentURL: URL,
    dynamicAnchorInfo: (name: String, baseURI: URL)? = nil,
    keywordNames: @autoclosure () -> [String]
  ) {
    guard let identity = cache.preparedLocationIdentity else { return }
    let request = PreparedLocationRequest(
      identity: identity,
      location: location,
      baseURI: baseURI,
      documentURL: documentURL,
      dynamicAnchorInfo: dynamicAnchorInfo,
      keywordNames: keywordNames()
    )
    registry.withLock { $0.diagnosticLocationRequests?.append(request) }
  }

  /// Preparation consumes the temporary requests exactly once. URL rendering
  /// happens on the returned value, outside the registry lock.
  func takeDiagnosticSnapshot() -> (ResourceCatalog, [PreparedLocationRequest]) {
    registry.withLock { registry in
      let requests = registry.diagnosticLocationRequests ?? []
      registry.diagnosticLocationRequests = nil
      // An admitted graph owns its bound targets separately. None of its
      // resolvers will read or mutate these legacy publication caches.
      registry.schemas.removeAll()
      registry.referenceTargets.removeAll()
      registry.dynamicTargets.removeAll()
      return (registry.catalog, requests)
    }
  }

  func discardDiagnosticLocationRequests() {
    guard preparesDiagnosticLocations else { return }
    registry.withLock { $0.diagnosticLocationRequests = nil }
  }

  /// Runs `operation` with `target` recorded as an active reference, or returns `nil`
  /// if following it would repeat an evaluation that is still in progress.
  ///
  /// Targets that can't be part of a loop aren't recorded.
  static func followingReference<Result>(
    to target: Schema,
    at instanceLocation: JSONPointer,
    operation: () -> Result
  ) -> Result? {
    guard (target.schema as? ObjectSchema)?.appliesInPlace == true else { return operation() }

    // Moving into an instance extends its location, so an equal location means the same value,
    // and the frames for that value are the innermost ones. Stopping at the first other location
    // keeps deeply recursive instances cheap.
    var frame = activeReference
    while let current = frame, current.instanceLocation == instanceLocation {
      if current.target.location == target.location,
        current.target.documentURL == target.documentURL,
        current.target.context.sharesStorage(with: target.context),
        // An anchor that has since come into scope can lead a `$dynamicRef` elsewhere.
        target.context.dynamicAnchorNames(in: current.scope)
          == target.context.dynamicAnchorNames(in: evaluationScope)
      {
        return nil
      }
      frame = current.parent
    }

    let entered = ReferenceFrame(
      target: target,
      instanceLocation: instanceLocation,
      scope: evaluationScope,
      parent: activeReference
    )
    return $activeReference.withValue(entered, operation: operation)
  }

  private func dynamicAnchorNames(in scope: DynamicScopeFrame?) -> Set<String> {
    if let scope, scope.context == ObjectIdentifier(storage), let effective = scope.effective {
      return Set(effective.keys)
    }
    return Set(dynamicScopes(in: scope).flatMap(\.keys))
  }

  var dynamicScopes: [DynamicScope] { dynamicScopes(in: Self.evaluationScope) }

  private func dynamicScopes(in scope: DynamicScopeFrame?) -> [DynamicScope] {
    // Materialize outermost-first order only for reference lookup, not on scope entry.
    var reversedScopes: [DynamicScope] = []
    var frame = scope
    let identifier = ObjectIdentifier(storage)
    while let current = frame {
      if current.context == identifier {
        reversedScopes.append(contentsOf: current.scopes.reversed())
      }
      frame = current.parent
    }
    return reversedScopes.reversed()
  }

  /// Outer frames have priority, then the first scope on that frame.
  /// The frozen path folds that rule at entry, making repeated recursion
  /// constant-time when it introduces no new anchor names.
  func withFrozenDynamicScopes<Result>(
    _ scopes: [DynamicScope],
    operation: () -> Result
  ) -> Result {
    let identifier = ObjectIdentifier(storage)
    let parent = Self.evaluationScope
    if let parent, parent.context == identifier, let effective = parent.effective,
      scopes.allSatisfy({ $0.keys.allSatisfy { effective[$0] != nil } })
    {
      return operation()
    }
    var effective: DynamicScope = [:]
    if let parent, parent.context == identifier, let existing = parent.effective {
      effective = existing
    } else {
      for scope in dynamicScopes { effective.merge(scope) { first, _ in first } }
    }
    for scope in scopes { effective.merge(scope) { first, _ in first } }
    let frame = DynamicScopeFrame(
      context: identifier,
      scopes: scopes,
      parent: parent,
      effective: effective
    )
    return Self.$evaluationScope.withValue(frame, operation: operation)
  }

  func dynamicAnchor(named name: String) -> DynamicScope.Value? {
    if let frame = Self.evaluationScope, frame.context == ObjectIdentifier(storage),
      let effective = frame.effective
    {
      return effective[name]
    }
    // A legacy or mixed frame chain can still use the established semantics.
    for scope in dynamicScopes {
      if let entry = scope[name] { return entry }
    }
    return nil
  }

  static func withFreshEvaluation<Result>(_ operation: () -> Result) -> Result {
    $evaluationScope.withValue(nil) {
      $activeReference.withValue(nil, operation: operation)
    }
  }

  func withDynamicScopes<Result>(_ scopes: [DynamicScope], operation: () -> Result) -> Result {
    let frame = DynamicScopeFrame(
      context: ObjectIdentifier(storage),
      scopes: scopes,
      parent: Self.evaluationScope
    )
    return Self.$evaluationScope.withValue(frame, operation: operation)
  }

  /// Validators used when the ``Keywords.Format`` keyword is present.
  var formatValidators: [String: any FormatValidator] {
    get { storage.formats.value }
    set { storage.formats.replaceLegacyValue(newValue) }
  }

  /// Set of active vocabularies that should be applied when creating schemas.
  /// If nil, all dialect keywords are available. If set, only keywords from
  /// these vocabularies will be processed.
  var activeVocabularies: Set<String>? {
    Self.vocabularyScopes[ObjectIdentifier(storage)]
  }

  func withActiveVocabularies<Result>(
    _ vocabularies: Set<String>?,
    operation: () -> Result
  ) -> Result {
    var scopes = Self.vocabularyScopes
    scopes[ObjectIdentifier(storage)] = vocabularies
    return Self.$vocabularyScopes.withValue(scopes, operation: operation)
  }

  /// Identifies a schema compiled for a dynamic anchor found in a dynamic scope.
  struct DynamicTargetKey: Hashable, Sendable {
    let document: URL
    let pointer: JSONPointer
    let baseURI: URL
  }

  private struct Registry: Sendable {
    var catalog: ResourceCatalog
    var schemas: [String: Schema] = [:]
    var referenceTargets: [URL: Schema] = [:]
    var dynamicTargets: [DynamicTargetKey: Schema] = [:]
    var diagnosticLocationRequests: [PreparedLocationRequest]?
  }

  /// Explicitly prepared validators own a frozen copy-on-write configuration.
  /// The legacy Context API retains its internal mutable registry semantics.
  /// Neither reading a prepared configuration nor constructing it needs locks.
  private enum ConfigurationCell<Value: Sendable>: Sendable {
    case frozen(Value)
    case legacy(LockIsolated<Value>)

    init(_ value: Value, frozen: Bool) {
      self = frozen ? .frozen(value) : .legacy(LockIsolated(value))
    }

    var value: Value {
      switch self {
      case .frozen(let value): value
      case .legacy(let cell): cell.read { $0 }
      }
    }

    func replaceLegacyValue(_ newValue: Value) {
      // Only internal legacy Context operations can mutate configuration.
      // A public Validator never exposes its underlying Context.
      guard case .legacy(let cell) = self else {
        preconditionFailure("Prepared validator configuration is immutable")
      }
      cell.withLock { $0 = newValue }
    }

    var isFrozen: Bool {
      if case .frozen = self { return true }
      return false
    }
  }

  /// Public schemas retain storage. Cached compiled graphs borrow it, so storage
  /// can own those graphs without a back edge. Every escaping reference target
  /// is promoted to an owning context before it is returned.
  private final class Storage: Sendable {
    let registry: LockIsolated<Registry>
    let remotes: ConfigurationCell<[String: JSONValue]>
    let formats: ConfigurationCell<[String: any FormatValidator]>
    let preparesDecisionPlan: Bool
    let preparedResourceIdentity: PreparedResourceIdentity?
    let preparesDiagnosticLocations: Bool

    init(
      remotes: [String: JSONValue],
      formats: [any FormatValidator],
      preparesDecisionPlan: Bool,
      collectsResourceIdentities: Bool,
      preparesDiagnosticLocations: Bool
    ) {
      self.preparesDecisionPlan = preparesDecisionPlan
      self.preparesDiagnosticLocations = preparesDecisionPlan || preparesDiagnosticLocations
      self.registry = LockIsolated(
        Registry(
          catalog: ResourceCatalog(collectsResourceIdentities: collectsResourceIdentities),
          diagnosticLocationRequests: self.preparesDiagnosticLocations ? [] : nil
        )
      )
      let frozen = preparesDecisionPlan || collectsResourceIdentities
      self.preparedResourceIdentity = frozen ? PreparedResourceIdentity() : nil
      self.remotes = ConfigurationCell(remotes, frozen: frozen)
      self.formats = ConfigurationCell(
        Dictionary(uniqueKeysWithValues: formats.map { ($0.formatName, $0) }),
        frozen: frozen
      )
    }
  }

  private let retainedStorage: Storage?
  private unowned let storage: Storage
  private var registry: LockIsolated<Registry> { storage.registry }

  private init(storage: Storage, retaining: Bool, dialect: Dialect, defaultDialect: Dialect) {
    self.storage = storage
    self.preparedResourceIdentity = storage.preparedResourceIdentity
    self.retainedStorage = retaining ? storage : nil
    self.dialect = dialect
    self.defaultDialect = defaultDialect
  }

  func borrowing() -> Context {
    retainedStorage == nil
      ? self
      : Context(
        storage: storage,
        retaining: false,
        dialect: dialect,
        defaultDialect: defaultDialect
      )
  }

  func retaining() -> Context {
    retainedStorage != nil
      ? self
      : Context(storage: storage, retaining: true, dialect: dialect, defaultDialect: defaultDialect)
  }

  func sharesStorage(with other: Context) -> Bool {
    storage === other.storage
  }

  func referenceTarget(for key: URL) -> Schema? {
    registry.read { $0.referenceTargets[key] }
  }

  /// Publish a compiled target once. A racing compiler reuses the first
  /// published value rather than replacing it while another call evaluates.
  func cacheReferenceTarget(_ schema: Schema, for key: URL) -> Schema {
    let cached = schema.cached(in: self)
    return registry.withLock { current in
      if let existing = current.referenceTargets[key] { return existing }
      current.referenceTargets[key] = cached
      return cached
    }
  }

  func dynamicTarget(for key: DynamicTargetKey) -> Schema? {
    registry.read { $0.dynamicTargets[key] }
  }

  func cacheDynamicTarget(_ schema: Schema, for key: DynamicTargetKey) -> Schema {
    let cached = schema.cached(in: self)
    return registry.withLock { current in
      if let existing = current.dynamicTargets[key] { return existing }
      current.dynamicTargets[key] = cached
      return cached
    }
  }

  @discardableResult
  func registerDocument(_ rawSchema: JSONValue, at url: URL) -> Bool {
    registry.withLock { $0.catalog.registerDocument(rawSchema, at: url) }
  }

  func registerIdentifier(_ url: URL, location: IdentifierLocation) {
    registry.withLock { $0.catalog.registerIdentifier(url, location: location) }
  }

  func registerAnchor(_ url: URL, at location: JSONPointer) {
    registry.withLock { $0.catalog.registerAnchor(url, at: location) }
  }

  func registerDynamicAnchor(_ name: String, at location: JSONPointer, baseURI: URL) {
    registry.withLock {
      $0.catalog.registerDynamicAnchor(name, at: location, baseURI: baseURI)
    }
  }

  func isAmbiguousResource(_ url: URL) -> Bool {
    registry.read { $0.catalog.isAmbiguousResource(url) }
  }

  /// Coherent initial resource lookup. Schema compilation and pointer traversal
  /// happen after this snapshot returns; only dictionary lookups occur under
  /// the existing registry lock.
  struct InitialResourceLookup: Sendable {
    enum Target: Sendable {
      case ambiguous
      case cached(Schema)
      case identified(ResourceCatalog.ResourceLocation)
      case notFound
    }

    // Draft 7 may refer to its own loaded meta-schema. Keep identifier
    // presence even when ambiguity or a cached schema takes precedence.
    let hasLocalIdentifier: Bool
    let target: Target
  }

  func initialResourceLookup(for url: URL) -> InitialResourceLookup {
    let cacheKey = url.absoluteString
    return registry.read {
      if $0.catalog.isAmbiguousResource(url) {
        return .init(
          hasLocalIdentifier: $0.catalog.identifiers[url] != nil,
          target: .ambiguous
        )
      }
      if let cached = $0.schemas[cacheKey] {
        return .init(
          hasLocalIdentifier: $0.catalog.identifiers[url] != nil,
          target: .cached(cached)
        )
      }
      if let location = $0.catalog.resourceLocation(for: url) {
        return .init(hasLocalIdentifier: true, target: .identified(location))
      }
      return .init(hasLocalIdentifier: false, target: .notFound)
    }
  }

  /// The URN compatibility path asks for the registered base location directly,
  /// rather than selecting a schema from the initial resource cache.
  func resourceLocation(for url: URL) -> ResourceCatalog.ResourceLocation? {
    registry.read { $0.catalog.resourceLocation(for: url) }
  }

  /// Index explicitly supplied documents before a Validator escapes preparation.
  /// Resolve no references and never retrieve new documents. Compile resource
  /// declarations in independent transient contexts: invalid, unreached
  /// supplied documents keep their normal deferred-error behavior, and their
  /// partial identifier registrations cannot pollute the reusable registry.
  func preindexSuppliedDocuments() {
    // Explicit compilation is the sole place that records duplicate resource
    // declarations; lazy legacy resolution keeps its established behavior.
    let supplied = remoteSchemaStorage
    let documents = supplied.sorted { $0.key < $1.key }
      .compactMap { uri, raw -> (URL, JSONValue)? in
        guard let url = URL(string: uri)?.absoluteURL, url.scheme != nil,
          url.fragment == nil
        else { return nil }
        return (url, raw)
      }
    guard !documents.isEmpty else {
      finishCollectingResourceIdentities()
      return
    }

    registry.withLock { $0.catalog.reserveSuppliedDocuments(documents) }

    let formats = Array(formatValidators.values)
    for (url, raw) in documents where ResourceCatalog.containsResourceIdentifier(raw) {
      let transient = Context(
        dialect: defaultDialect,
        remoteSchema: supplied,
        formatValidators: formats,
        preparesDecisionPlan: false,
        collectsResourceIdentities: true
      )
      guard let indexed = try? Schema(rawSchema: raw, context: transient, baseURI: url) else {
        continue
      }

      let discovered = indexed.context.registry.read { $0.catalog }
      registry.withLock { $0.catalog.merge(discovered) }
    }

    finishCollectingResourceIdentities()
  }

  /// Transfer the already discovered documents and identities without
  /// retaining the source context, or compiling every supplied document twice.
  /// The isolated recipient continues collision checking during edge binding.
  func importPreparedResourceCatalog(from source: Context) {
    let discovered = source.registry.read { $0.catalog }
    registry.withLock { $0.catalog.merge(discovered) }
  }

  func finishCollectingResourceIdentities() {
    registry.withLock { $0.catalog.finishCollectingResourceIdentities() }
  }

  func cacheSchema(_ schema: Schema, at uri: String) {
    let cached = schema.cached(in: self)
    registry.withLock { $0.schemas[uri] = cached }
  }

  public convenience init(
    dialect: Dialect,
    remoteSchema: [String: JSONValue] = [:],
    formatValidators: [any FormatValidator] = []
  ) {
    self.init(
      dialect: dialect,
      remoteSchema: remoteSchema,
      formatValidators: formatValidators,
      preparesDecisionPlan: false
    )
  }

  init(
    dialect: Dialect,
    remoteSchema: [String: JSONValue],
    formatValidators: [any FormatValidator],
    preparesDecisionPlan: Bool,
    collectsResourceIdentities: Bool = false,
    preparesDiagnosticLocations: Bool = false
  ) {
    let storage = Storage(
      remotes: remoteSchema,
      formats: formatValidators,
      preparesDecisionPlan: preparesDecisionPlan,
      collectsResourceIdentities: collectsResourceIdentities,
      preparesDiagnosticLocations: preparesDiagnosticLocations
    )
    self.storage = storage
    self.preparedResourceIdentity = storage.preparedResourceIdentity
    self.retainedStorage = storage
    self.dialect = dialect
    self.defaultDialect = dialect
  }

  var preparesDecisionPlan: Bool { storage.preparesDecisionPlan }
  var hasFrozenConfiguration: Bool { storage.remotes.isFrozen && storage.formats.isFrozen }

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
