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
    registry.read { $0.rootRawSchema }
  }

  /// Identifies where a `$id` lives: which document and what JSON pointer inside it.
  struct IdentifierLocation: Sendable {
    let document: URL
    let pointer: JSONPointer
    let dialect: Dialect
  }

  var identifierRegistry: [URL: IdentifierLocation] {
    registry.read { $0.identifiers }
  }

  /// Cache of every raw schema document we've loaded, keyed by canonical document URL.
  var documentCache: [URL: SchemaDocument] {
    registry.read { $0.documents }
  }

  /// Per-document map of `$dynamicAnchor` names to their location and base URI.
  var documentDynamicAnchors: [URL: [String: (pointer: JSONPointer, baseURI: URL)]] {
    registry.read { $0.dynamicAnchors }
  }

  var remoteSchemaStorage: [String: JSONValue] {
    get { storage.remotes.value }
    set { storage.remotes.replaceLegacyValue(newValue) }
  }

  var schemaCache: [String: Schema] {
    registry.read { $0.schemas }
  }

  var anchors: [URL: JSONPointer] {
    registry.read { $0.anchors }
  }

  var dynamicAnchorVersion: Int {
    registry.read { $0.dynamicAnchorVersion }
  }

  typealias DynamicScope = [String: (document: URL, pointer: JSONPointer, baseURI: URL)]

  /// An immutable frame shares its parent instead of copying the accumulated scope prefix.
  final class DynamicScopeFrame: Sendable {
    let context: ObjectIdentifier
    let scopes: [DynamicScope]
    let parent: DynamicScopeFrame?

    init(context: ObjectIdentifier, scopes: [DynamicScope], parent: DynamicScopeFrame?) {
      self.context = context
      self.scopes = scopes
      self.parent = parent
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
    Set(dynamicScopes(in: scope).flatMap(\.keys))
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
    var rootRawSchema: JSONValue?
    var identifiers: [URL: IdentifierLocation] = [:]
    /// Populated only when explicit Validator compilation pre-indexes supplied
    /// resources. Conflicting URI identities cannot be resolved by cache order.
    var ambiguousResourceURLs: Set<URL> = []
    var isCollectingResourceIdentities: Bool = false
    var documents: [URL: SchemaDocument] = [:]
    var dynamicAnchors: [URL: [String: (pointer: JSONPointer, baseURI: URL)]] = [:]
    /// Increments whenever a dynamic anchor is registered, invalidating memoized resource scopes.
    var dynamicAnchorVersion = 0
    var schemas: [String: Schema] = [:]
    var referenceTargets: [URL: Schema] = [:]
    var dynamicTargets: [DynamicTargetKey: Schema] = [:]
    var anchors: [URL: JSONPointer] = [:]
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

    init(
      remotes: [String: JSONValue],
      formats: [any FormatValidator],
      preparesDecisionPlan: Bool,
      collectsResourceIdentities: Bool
    ) {
      self.preparesDecisionPlan = preparesDecisionPlan
      self.registry = LockIsolated(
        Registry(isCollectingResourceIdentities: collectsResourceIdentities)
      )
      let frozen = preparesDecisionPlan || collectsResourceIdentities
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

  func cacheReferenceTarget(_ schema: Schema, for key: URL) {
    let cached = schema.cached(in: self)
    registry.withLock { $0.referenceTargets[key] = cached }
  }

  func dynamicTarget(for key: DynamicTargetKey) -> Schema? {
    registry.read { $0.dynamicTargets[key] }
  }

  func cacheDynamicTarget(_ schema: Schema, for key: DynamicTargetKey) {
    let cached = schema.cached(in: self)
    registry.withLock { $0.dynamicTargets[key] = cached }
  }

  /// Returns whether this is the first registered document. The root raw schema
  /// is retained for legacy context operations, but stores no shared dialect.
  @discardableResult
  func registerDocument(_ rawSchema: JSONValue, at url: URL) -> Bool {
    registry.withLock {
      let isFirst = $0.rootRawSchema == nil
      if isFirst { $0.rootRawSchema = rawSchema }
      if $0.documents[url] == nil {
        $0.documents[url] = SchemaDocument(url: url, rawSchema: rawSchema)
      }
      return isFirst
    }
  }

  func registerIdentifier(_ url: URL, location: IdentifierLocation) {
    let resourceURL = url.withoutFragment ?? url
    registry.withLock {
      if let previous = $0.identifiers[url] {
        if $0.isCollectingResourceIdentities,
          !Self.samePhysicalResource(
            previous,
            documents: $0.documents,
            location,
            otherDocuments: $0.documents
          )
        {
          $0.ambiguousResourceURLs.insert(url)
        }
        return
      }
      $0.identifiers[url] = location
      if $0.documents[resourceURL] == nil, let document = $0.documents[location.document] {
        $0.documents[resourceURL] = SchemaDocument(
          url: resourceURL,
          rawSchema: document.rawSchema
        )
      }
    }
  }

  func registerAnchor(_ url: URL, at location: JSONPointer) {
    registry.withLock {
      if $0.anchors[url] == nil { $0.anchors[url] = location }
    }
  }

  func registerDynamicAnchor(_ name: String, at location: JSONPointer, baseURI: URL) {
    let document = baseURI.withoutFragment ?? baseURI
    registry.withLock {
      if $0.dynamicAnchors[document]?[name] == nil {
        $0.dynamicAnchors[document, default: [:]][name] = (location, baseURI)
        $0.dynamicAnchorVersion += 1
      }
    }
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

  func isAmbiguousResource(_ url: URL) -> Bool {
    registry.read { $0.ambiguousResourceURLs.contains(url) }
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

    // Reserve physical retrieval identities first. Otherwise a different
    // document's canonical or nested identifier could shadow a retrieval URL.
    registry.withLock { current in
      for (url, raw) in documents {
        if let previous = current.documents[url] {
          if previous.rawSchema != raw { current.ambiguousResourceURLs.insert(url) }
        } else {
          current.documents[url] = SchemaDocument(url: url, rawSchema: raw)
        }
      }
    }

    let formats = Array(formatValidators.values)
    for (url, raw) in documents where Self.containsResourceIdentifier(raw) {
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

      let discovered = indexed.context.registry.read { $0 }
      registry.withLock { current in
        for (documentURL, document) in discovered.documents {
          if let previous = current.documents[documentURL] {
            // Alias entries carry the whole document. Two different raw
            // documents cannot share that URI without an ambiguous pointer base.
            if previous.rawSchema != document.rawSchema {
              current.ambiguousResourceURLs.insert(documentURL)
            }
          } else {
            current.documents[documentURL] = document
          }
        }

        current.ambiguousResourceURLs.formUnion(discovered.ambiguousResourceURLs)
        for (resourceURL, identifier) in discovered.identifiers {
          if let previous = current.identifiers[resourceURL] {
            if !Self.samePhysicalResource(
              previous,
              documents: current.documents,
              identifier,
              otherDocuments: discovered.documents
            ) {
              current.ambiguousResourceURLs.insert(resourceURL)
            }
          } else {
            current.identifiers[resourceURL] = identifier
          }
        }

        for (anchorURL, pointer) in discovered.anchors where current.anchors[anchorURL] == nil {
          current.anchors[anchorURL] = pointer
        }
        for (resourceURL, anchors) in discovered.dynamicAnchors {
          for (name, anchor) in anchors where current.dynamicAnchors[resourceURL]?[name] == nil {
            current.dynamicAnchors[resourceURL, default: [:]][name] = anchor
            current.dynamicAnchorVersion += 1
          }
        }
      }
    }

    finishCollectingResourceIdentities()
  }

  private func finishCollectingResourceIdentities() {
    // An identifier whose physical pointer base is ambiguous must also fail
    // closed. Propagate through nested aliases with a finite worklist, independent
    // of dictionary traversal order.
    registry.withLock { current in
      current.isCollectingResourceIdentities = false
      guard !current.ambiguousResourceURLs.isEmpty else { return }
      var dependents: [URL: [URL]] = [:]
      for (resourceURL, identifier) in current.identifiers {
        dependents[identifier.document, default: []].append(resourceURL)
      }
      var pending = Array(current.ambiguousResourceURLs)
      while let url = pending.popLast() {
        for dependent in dependents[url] ?? []
        where current.ambiguousResourceURLs.insert(dependent).inserted {
          pending.append(dependent)
        }
      }
    }
  }

  private static func containsResourceIdentifier(_ raw: JSONValue) -> Bool {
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
    collectsResourceIdentities: Bool = false
  ) {
    let storage = Storage(
      remotes: remoteSchema,
      formats: formatValidators,
      preparesDecisionPlan: preparesDecisionPlan,
      collectsResourceIdentities: collectsResourceIdentities
    )
    self.storage = storage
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
