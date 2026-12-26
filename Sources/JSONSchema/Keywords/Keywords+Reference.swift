import Foundation

/// A keyword that applies a schema from somewhere else.
protocol ReferenceKeyword: CoreKeyword, FailureSource {
  /// Whether the target depends on the dynamic scope.
  static var isDynamic: Bool { get }
  var referenceURI: String { get }
  var resolver: ReferenceResolver { get }
  /// The target that the reference has been connected with. If it is dynamic, that is only right
  /// if an evaluation started in the resource that the reference is part of.
  var connectedTarget: Unmanaged<CompiledSchema>? { get }

  /// Connects the reference with its target in the document that both are part of.
  func connect(to root: CompiledSchema) -> Bool
}

extension ReferenceKeyword {
  package static var appliesInPlace: Bool { true }
  package var role: KeywordRole { .other(.references) }

  /// Finds the target, or fails if there is none.
  func target(in evaluation: inout Evaluation) -> CompiledSchema? {
    findTarget(in: &evaluation)?.takeUnretainedValue()
  }

  @inline(__always)
  private func findTarget(in evaluation: inout Evaluation) -> Unmanaged<CompiledSchema>? {
    knownTarget(in: evaluation) ?? resolve(in: &evaluation)
  }

  package func evaluate(
    _ instance: JSONValue,
    beside siblings: inout SiblingResults,
    in evaluation: inout Evaluation
  ) -> Evaluation.Outcome {
    guard let target = findTarget(in: &evaluation) else { return .invalid }

    let failures = evaluation.failureCount
    let outcome = target._withUnsafeGuaranteedRef {
      evaluation.follow(Self.name, to: $0, instance: instance)
    }
    switch outcome {
    case .valid:
      return .valid
    case .invalid:
      return evaluation.fail(self, causedByFailuresSince: failures, target: target)
    case .incomplete:
      return evaluation.abandon(self, since: failures, target: target)
    case nil:
      return evaluation.failLoop(self)
    }
  }

  func issue(with instance: JSONValue, detail: Int) -> ValidationIssue {
    .referenceValidationFailure(ref: referenceURI, errors: [])
  }

  /// The target, if it was connected or if evaluations have followed the reference before.
  @inline(__always)
  private func knownTarget(in evaluation: borrowing Evaluation) -> Unmanaged<CompiledSchema>? {
    if let connectedTarget,
      !Self.isDynamic
        || evaluation.dynamicScope.isOutermost(ObjectIdentifier(context.resource))
    {
      return connectedTarget
    }
    return evaluation.target(of: ObjectIdentifier(self), isDynamic: Self.isDynamic)
  }

  // Inlining this would reserve memory for it even if the target is known.
  @inline(never)
  private func resolve(in evaluation: inout Evaluation) -> Unmanaged<CompiledSchema>? {
    do {
      let target = try resolver.target(isDynamic: Self.isDynamic, in: &evaluation)
      evaluation.setTarget(target, of: ObjectIdentifier(self))
      return target.schema
    } catch let error as ReferenceResolverError {
      _ = evaluation.fail(self, .invalidReference(error.description))
    } catch {
      _ = evaluation.fail(self, .invalidReference("Unable to resolve schema -- \(error)"))
    }
    return nil
  }
}

extension Keywords {
  package final class Reference: ReferenceKeyword {
    package static let name = "$ref"
    static let isDynamic = false

    package let value: JSONValue
    package let context: KeywordContext
    let referenceURI: String
    let resolver: ReferenceResolver
    /// Only changes before any other thread can see the schema.
    nonisolated(unsafe) private(set) var connectedTarget: Unmanaged<CompiledSchema>?

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.referenceURI = value.string ?? ""
      self.resolver = ReferenceResolver(
        context: context.context,
        referenceURI: referenceURI,
        resource: context.resource
      )
    }

    package func register() {
      context.context.registerReference()
      context.linker?.add(self)
    }

    func connect(to root: CompiledSchema) -> Bool {
      guard referenceURI.isPlainPointerFragment, context.resource === root.resource,
        let target = root.subschema(at: JSONPointer(from: referenceURI).path[...])
      else { return false }
      connectedTarget = Unmanaged.passUnretained(target)
      return true
    }
  }

  package final class DynamicReference: ReferenceKeyword {
    package static let name = "$dynamicRef"
    static let isDynamic = true

    package let value: JSONValue
    package let context: KeywordContext
    let referenceURI: String
    let resolver: ReferenceResolver
    /// Only changes before any other thread can see the schema.
    nonisolated(unsafe) private(set) var connectedTarget: Unmanaged<CompiledSchema>?

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.referenceURI = value.string ?? ""
      self.resolver = ReferenceResolver(
        context: context.context,
        referenceURI: referenceURI,
        resource: context.resource
      )
    }

    package func register() {
      context.context.registerReference()
      context.linker?.add(self)
    }

    /// An anchor of the resource that an evaluation starts in can't be overridden by any other,
    /// so the target is known if the reference is to one of its own resource.
    func connect(to root: CompiledSchema) -> Bool {
      guard referenceURI.isPlainNameFragment, context.resource === root.resource,
        let anchor = context.context.dynamicAnchors(of: root.resource.url)?[
          String(referenceURI.dropFirst())
        ],
        let target = root.subschema(at: anchor.pointer.path[...]),
        target.isEquivalent(toCompilationWith: anchor.baseURI)
      else { return false }
      connectedTarget = Unmanaged.passUnretained(target)
      return true
    }
  }
}

enum ReferenceResolverError: Error, CustomStringConvertible {
  case invalidReferenceURI(String)
  case metaSchemaLoadFailed(Error)
  case unresolvedReference(URL)

  var description: String {
    switch self {
    case .invalidReferenceURI(let uri):
      return "Invalid reference URI: \(uri)"
    case .metaSchemaLoadFailed(let error):
      return "Failed to load metaschema: \(error)"
    case .unresolvedReference(let url):
      return "Unable to resolve $ref '\(url.absoluteString)'"
    }
  }
}

struct ReferenceResolver {
  let context: Context
  let referenceURI: String
  /// The resource that the reference is in.
  let resource: SchemaResource

  private var baseURI: URL { resource.uri }

  init(context: Context, referenceURI: String, resource: SchemaResource) {
    self.context = context
    self.referenceURI = referenceURI
    self.resource = resource
  }

  /// What the reference leads to outside of any dynamic scope.
  private final class Resolution: Sendable {
    /// Local schemas are owned by the context's storage, which never replaces them. A resolver
    /// they may contain can only borrow them.
    unowned(unsafe) let target: CompiledSchema
    /// Metaschemas have independent contexts, which have to be kept alive. They can't contain
    /// this resolver.
    let external: Schema?
    /// The version of the context's dynamic anchors that includes those of the target.
    let anchorVersion: Int
    let dynamicAnchor: DynamicAnchorReference?

    init(
      target: CompiledSchema,
      external: Schema? = nil,
      anchorVersion: Int,
      dynamicAnchor: DynamicAnchorReference? = nil
    ) {
      self.target = target
      self.external = external
      self.anchorVersion = anchorVersion
      self.dynamicAnchor = dynamicAnchor
    }
  }

  /// What a `$dynamicRef` looks for in the dynamic scope.
  private final class DynamicAnchorReference: Sendable {
    let name: String
    /// The resource that the initial target belongs to.
    let resource: URL
    /// Whether that resource declares the anchor too. Without this "bookend" the reference
    /// behaves like a regular `$ref`. Anchors are only ever added.
    private let isBookended = LockIsolated(false)

    init(name: String, resource: URL) {
      self.name = name
      self.resource = resource
    }

    func isBookended(in context: Context) -> Bool {
      if isBookended.read({ $0 }) { return true }
      guard context.dynamicAnchors(of: resource)?[name] != nil else { return false }
      isBookended.withLock { $0 = true }
      return true
    }
  }

  private let resolution = LockIsolated<Resolution?>(nil)

  /// Resolves the reference outside of an evaluation, so with an empty dynamic scope.
  func resolveSchema(isDynamic: Bool) throws -> Schema {
    var evaluation = Evaluation(isRecording: false)
    let schema = try target(isDynamic: isDynamic, in: &evaluation).schema.takeUnretainedValue()
    if let external = resolution.read({ $0?.external }) { return external }
    return Schema(schema: schema, context: schema.context.retaining())
  }

  /// The schema that the reference leads to in the current dynamic scope.
  ///
  /// The target is only guaranteed to stay alive during the evaluation, whose root schema keeps
  /// the context's storage alive.
  func target(
    isDynamic: Bool,
    in evaluation: inout Evaluation
  ) throws -> ResolvedReferences.Target {
    // Share only the static target; dynamic overrides depend on the current evaluation.
    let resolution = try resolution.read { $0 } ?? resolve()
    evaluation.dynamicScope.update(to: resolution.anchorVersion, in: context)

    // Per JSON Schema 2020-12 §8.2.3.2, a `$dynamicRef` only triggers
    // dynamic-scope traversal if the reference's INITIAL TARGET resource
    // (the resource that `$dynamicRef` would land in when treated as a
    // regular `$ref`) also defines a matching `$dynamicAnchor`
    // ("bookending"). If not, the reference behaves like a regular `$ref`
    // to a same-named `$anchor`.
    let target = Unmanaged.passUnretained(resolution.target)
    guard isDynamic, let reference = resolution.dynamicAnchor else {
      return ResolvedReferences.Target(schema: target)
    }
    let scope = evaluation.dynamicScope
    guard reference.isBookended(in: context) else {
      return .init(schema: target, scope: scope.dependencyOnAnchors)
    }
    guard let (base, anchor, dependency) = scope.anchor(named: reference.name, in: context) else {
      return .init(schema: target, scope: scope.dependencyOnEverything)
    }

    // Dynamic targets are compiled once per anchor, not once per evaluation.
    let key = Context.DynamicTargetKey(
      document: base.url,
      pointer: anchor.pointer,
      baseURI: anchor.baseURI
    )
    if let cached = context.dynamicTarget(for: key) {
      return .init(schema: Unmanaged.passUnretained(cached.schema), scope: dependency)
    }
    guard let schema = try schema(at: anchor.pointer, in: base.url, baseURI: anchor.baseURI) else {
      return .init(schema: target, scope: dependency)
    }
    let cached = context.cacheDynamicTarget(schema, for: key)
    evaluation.dynamicScope.refresh(context)
    return .init(schema: Unmanaged.passUnretained(cached.schema), scope: dependency)
  }

  /// Compiles the initial target. Racing evaluations may each do so; the first one that is
  /// stored wins, and all of them use it.
  private func resolve() throws -> Resolution {
    let resolution: Resolution
    if let target = compiledLocalTarget() {
      context.retainReferenceTarget(target)
      resolution = Resolution(target: target, anchorVersion: context.dynamicAnchorVersion)
    } else {
      resolution = try resolveURL()
    }
    return self.resolution.withLock { stored in
      if let stored { return stored }
      stored = resolution
      return resolution
    }
  }

  /// The target of a reference that is only a pointer, such as `#/$defs/name`, if it was compiled
  /// along with the rest of the resource. Finding it doesn't involve any URLs.
  private func compiledLocalTarget() -> CompiledSchema? {
    guard referenceURI.isPlainPointerFragment, !context.hasPointerLikeAnchors else { return nil }
    let url = resource.url.absoluteString
    // Metaschemas are loaded separately, even for references inside them.
    guard url.hasPrefix("http"), url != context.dialect.rawValue else { return nil }

    var root = context.schemaCache[url]?.schema
    if root == nil, let location = context.identifierRegistry[resource.url] {
      root = context.documentCache[location.document]?
        .compiledSchema(at: location.pointer, baseURI: location.document)
    }
    return root?.subschema(at: JSONPointer(from: referenceURI).path[...])
  }

  private func resolveURL() throws -> Resolution {
    guard let refURL = URL(string: referenceURI, relativeTo: baseURI)?.absoluteURL else {
      throw ReferenceResolverError.invalidReferenceURI(referenceURI)
    }

    var schema = try context.referenceTarget(for: refURL) ?? self.schema(for: refURL)
    let isLocal = schema.context.sharesStorage(with: context)
    if isLocal { schema = context.cacheReferenceTarget(schema, for: refURL) }

    var dynamicAnchor: DynamicAnchorReference?
    if let name = refURL.fragment, !name.isEmpty {
      // Use the resolved target's resource so retrieval aliases use the
      // canonical `$dynamicAnchor` registrations too.
      dynamicAnchor = DynamicAnchorReference(
        name: name,
        resource: schema.schema.isBoolean
          ? refURL.withoutFragment ?? refURL : schema.schema.resource.url
      )
    }

    return Resolution(
      target: schema.schema,
      external: isLocal ? nil : schema,
      anchorVersion: context.dynamicAnchorVersion,
      dynamicAnchor: dynamicAnchor
    )
  }

  private func schema(for refURL: URL) throws -> Schema {
    let referenceURL = refURL.withoutFragment ?? refURL
    var fragment = refURL.fragment(percentEncoded: false)

    if refURL.scheme == "urn", let range = referenceURI.range(of: "#") {
      fragment = String(referenceURI.suffix(from: range.upperBound))
    }

    // Fetch the base schema
    let baseSchema = try fetchSchema(for: referenceURL)

    if let resolved = try resolveFragmentOrAnchor(
      for: refURL,
      fragment: fragment,
      in: baseSchema
    ) {
      return resolved
    }

    if let fragment, !fragment.isEmpty {
      throw ReferenceResolverError.unresolvedReference(refURL)
    }
    return baseSchema
  }

  private func fetchSchema(for referenceURL: URL) throws -> Schema {
    if let meta = try loadMetaSchemaIfNeeded(referenceURL) { return meta }
    if let cached = cachedSchema(for: referenceURL) { return cached }
    if let identified = try resolveIdentifier(for: referenceURL) { return identified }
    if let remote = try loadRemoteSchema(for: referenceURL) { return remote }
    if let workaround = try resolveURNWorkaround(for: referenceURL) { return workaround }
    throw ReferenceResolverError.unresolvedReference(referenceURL)
  }

  private func loadMetaSchemaIfNeeded(_ referenceURL: URL) throws -> Schema? {
    guard context.dialect.rawValue == referenceURL.absoluteString else { return nil }
    do {
      return try context.dialect.loadMetaSchema()
    } catch {
      throw ReferenceResolverError.metaSchemaLoadFailed(error)
    }
  }

  private func cachedSchema(for referenceURL: URL) -> Schema? {
    context.schemaCache[referenceURL.absoluteString]
  }

  /// Returns part of a document as a schema, or `nil` if there is nothing at the location.
  private func schema(
    at pointer: JSONPointer,
    in document: URL,
    baseURI: URL
  ) throws -> Schema? {
    guard let document = context.documentCache[document] else { return nil }
    if let compiled = document.compiledSchema(at: pointer, baseURI: baseURI) {
      return Schema(schema: compiled, context: context)
    }
    guard let rawSchema = document.value(at: pointer) else { return nil }
    return try Schema(rawSchema: rawSchema, location: pointer, context: context, baseURI: baseURI)
  }

  private func resolveIdentifier(for referenceURL: URL) throws -> Schema? {
    guard let location = context.identifierRegistry[referenceURL] else { return nil }
    guard
      let schema = try schema(
        at: location.pointer,
        in: location.document,
        baseURI: location.document
      )
    else { throw ReferenceResolverError.unresolvedReference(referenceURL) }
    context.cacheSchema(schema, at: referenceURL.absoluteString)
    return schema
  }

  private func loadRemoteSchema(for referenceURL: URL) throws -> Schema? {
    guard let rawSchema = context.remoteSchemaStorage[referenceURL.absoluteString] else {
      return nil
    }
    let schema = try Schema(
      rawSchema: rawSchema,
      location: .init(),
      context: context,
      baseURI: referenceURL
    )
    let uri = schema.schema.uri.absoluteString
    context.cacheSchema(schema, at: uri)
    context.cacheSchema(schema, at: referenceURL.absoluteString)
    return schema
  }

  private func resolveURNWorkaround(for referenceURL: URL) throws -> Schema? {
    guard referenceURL.scheme == "urn",
      referenceURI.hasPrefix("#") || referenceURI.hasPrefix(baseURI.absoluteString)
    else { return nil }
    guard let location = context.identifierRegistry[baseURI],
      let schema = try schema(
        at: location.pointer,
        in: location.document,
        baseURI: location.document
      )
    else { throw ReferenceResolverError.unresolvedReference(referenceURL) }
    context.cacheSchema(schema, at: referenceURL.absoluteString)
    return schema
  }

  private func resolveFragmentOrAnchor(
    for referenceURL: URL,
    fragment: String?,
    in baseSchema: Schema
  ) throws -> Schema? {
    if let anchorLocation = context.anchors[referenceURL] {
      return try resolveSchemaFragment(for: referenceURL, pointer: anchorLocation, in: baseSchema)
    }
    if let fragment, !fragment.isEmpty {
      guard fragment.hasPrefix("/") else {
        if !baseSchema.schema.isBoolean,
          var components = URLComponents(url: baseSchema.schema.uri, resolvingAgainstBaseURL: true)
        {
          components.fragment = fragment
          if let canonicalURL = components.url, let anchorLocation = context.anchors[canonicalURL] {
            return try resolveSchemaFragment(
              for: canonicalURL,
              pointer: anchorLocation,
              in: baseSchema
            )
          }
        }
        throw ReferenceResolverError.unresolvedReference(referenceURL)
      }
      let pointer = baseSchema.location.appending(pointer: JSONPointer(from: fragment))
      return try resolveSchemaFragment(for: referenceURL, pointer: pointer, in: baseSchema)
    }
    return nil
  }

  private func resolveSchemaFragment(
    for referenceURL: URL,
    pointer: JSONPointer,
    in schema: Schema
  ) throws -> Schema? {
    let adjustedPointer = pointer.relative(toBase: schema.location)
    if adjustedPointer.isRoot { return schema }

    guard case .object = schema.rawSchema else { return nil }
    let path = adjustedPointer.path
    if schema.context.sharesStorage(with: context),
      schema.location.path.count + path.count == pointer.path.count,
      let compiled = schema.schema.subschema(at: path[...])
    {
      return Schema(schema: compiled, context: context)
    }

    var subRawSchema = schema.rawSchema
    var targetBaseURI = schema.schema.uri
    for (index, component) in adjustedPointer.path.enumerated() {
      guard let child = subRawSchema.value(at: JSONPointer(path: [component])) else { return nil }
      subRawSchema = child
      // The starting schema has already processed its ID; the target processes
      // its own ID during construction. Only intermediate resources need rebasing.
      if index < adjustedPointer.path.count - 1,
        let identifier = child.object?["$id"]?.string,
        let resource = URL(string: identifier, relativeTo: targetBaseURI)?.absoluteURL
      {
        targetBaseURI = resource
      }
    }
    return try Schema(
      rawSchema: subRawSchema,
      location: pointer,
      context: context,
      baseURI: targetBaseURI
    )
  }
}

extension String {
  /// Whether a reference is `#`, or a `#` and a pointer that means the same in a URL and on its own.
  fileprivate var isPlainPointerFragment: Bool {
    var characters = utf8.makeIterator()
    guard characters.next() == UInt8(ascii: "#") else { return false }
    guard let first = characters.next() else { return true }
    guard first == UInt8(ascii: "/") else { return false }
    while let character = characters.next() {
      guard character.isUnescapedInFragment else { return false }
    }
    return true
  }

  /// Whether a reference is a `#` and an anchor whose name means the same in a URL and on its own.
  fileprivate var isPlainNameFragment: Bool {
    let name = utf8.dropFirst()
    return first == "#" && !name.isEmpty
      && name.allSatisfy {
        $0.isASCIILetter || $0.isASCIIDigit || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: "-")
      }
  }
}
