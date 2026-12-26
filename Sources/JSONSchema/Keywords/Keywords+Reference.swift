import Foundation

/// A keyword that applies a schema from somewhere else.
protocol ReferenceKeyword: CoreKeyword, EvaluatedKeyword, FailureSource {
  static var isDynamic: Bool { get }
  var referenceURI: String { get }
  var resolver: ReferenceResolver { get }
}

extension ReferenceKeyword {
  package static var appliesInPlace: Bool { true }

  package func evaluate(
    _ instance: JSONValue,
    beside siblings: inout SiblingResults,
    in evaluation: inout Evaluation
  ) -> Evaluation.Outcome {
    let target: any EvaluableSchema
    do {
      target = try resolver.target(isDynamic: Self.isDynamic, in: &evaluation)
    } catch let error as ReferenceResolverError {
      return evaluation.fail(self, .invalidReference(error.description))
    } catch {
      return evaluation.fail(self, .invalidReference("Unable to resolve schema -- \(error)"))
    }

    let failures = evaluation.failureCount
    switch evaluation.follow(Self.name, to: target, instance: instance) {
    case .valid:
      return .valid
    case .invalid:
      return evaluation.fail(
        self,
        .referenceValidationFailure(ref: referenceURI, errors: []),
        causedByFailuresSince: failures,
        target: target
      )
    case .incomplete:
      return evaluation.abandon(self, since: failures, target: target)
    case nil:
      return evaluation.failLoop(self)
    }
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
  }

  package final class DynamicReference: ReferenceKeyword {
    package static let name = "$dynamicRef"
    static let isDynamic = true

    package let value: JSONValue
    package let context: KeywordContext
    let referenceURI: String
    let resolver: ReferenceResolver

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

  private enum InitialTarget: Sendable {
    /// Local schemas are owned by the context's storage, which never replaces them. A resolver
    /// they may contain can only borrow them.
    case local(BorrowedSchema)
    /// Metaschemas have independent contexts and cannot contain this resolver.
    case external(Schema)

    var schema: any EvaluableSchema {
      switch self {
      case .local(let borrowed): borrowed.schema
      case .external(let schema): schema.schema
      }
    }
  }

  private struct BorrowedSchema: Sendable {
    unowned(unsafe) let schema: any EvaluableSchema
  }

  /// What a `$dynamicRef` looks for in the dynamic scope.
  private struct DynamicAnchorReference: Sendable {
    let name: String
    /// The resource that the initial target belongs to.
    let resource: URL
    /// Whether that resource declares the anchor too. Without this "bookend" the reference
    /// behaves like a regular `$ref`. Anchors are only ever added.
    var isBookended = false
  }

  private struct Resolution: Sendable {
    let target: InitialTarget
    /// The version of the context's dynamic anchors that includes those of the target.
    let anchorVersion: Int
    var dynamicAnchor: DynamicAnchorReference?
  }

  private let resolution = LockIsolated<Resolution?>(nil)

  /// Resolves the reference outside of an evaluation, so with an empty dynamic scope.
  func resolveSchema(isDynamic: Bool) throws -> Schema {
    var evaluation = Evaluation()
    let schema = try target(isDynamic: isDynamic, in: &evaluation)
    if case .external(let external)? = resolution.read({ $0?.target }) { return external }
    return Schema(schema: schema, context: schema.context.retaining())
  }

  /// The schema that the reference leads to in the current dynamic scope.
  ///
  /// The target is only guaranteed to stay alive during the evaluation, whose root schema keeps
  /// the context's storage alive.
  func target(
    isDynamic: Bool,
    in evaluation: inout Evaluation
  ) throws -> any EvaluableSchema {
    // Share only the static target; dynamic overrides depend on the current evaluation.
    let resolution = try resolution.read { $0 } ?? resolve()
    evaluation.dynamicScope.update(to: resolution.anchorVersion, in: context)

    // Per JSON Schema 2020-12 §8.2.3.2, a `$dynamicRef` only triggers
    // dynamic-scope traversal if the reference's INITIAL TARGET resource
    // (the resource that `$dynamicRef` would land in when treated as a
    // regular `$ref`) also defines a matching `$dynamicAnchor`
    // ("bookending"). If not, the reference behaves like a regular `$ref`
    // to a same-named `$anchor`.
    guard isDynamic, let anchor = resolution.dynamicAnchor, isBookended(anchor),
      let (document, target) = evaluation.dynamicScope.anchor(named: anchor.name, in: context)
    else { return resolution.target.schema }

    // Dynamic targets are compiled once per anchor, not once per evaluation.
    let key = Context.DynamicTargetKey(
      document: document,
      pointer: target.pointer,
      baseURI: target.baseURI
    )
    if let cached = context.dynamicTarget(for: key) { return cached.schema }
    guard let schema = try schema(at: target.pointer, in: document, baseURI: target.baseURI) else {
      return resolution.target.schema
    }
    let cached = context.cacheDynamicTarget(schema, for: key)
    evaluation.dynamicScope.refresh(context)
    return cached.schema
  }

  private func isBookended(_ anchor: DynamicAnchorReference) -> Bool {
    if anchor.isBookended { return true }
    guard context.dynamicAnchors(of: anchor.resource)?[anchor.name] != nil else { return false }
    resolution.withLock { $0?.dynamicAnchor?.isBookended = true }
    return true
  }

  /// Compiles the initial target. Racing evaluations may each do so; the first one that is
  /// stored wins, and all of them use it.
  private func resolve() throws -> Resolution {
    let resolution: Resolution
    if let target = compiledLocalTarget() {
      context.retainReferenceTarget(target)
      resolution = Resolution(
        target: .local(BorrowedSchema(schema: target)),
        anchorVersion: context.dynamicAnchorVersion
      )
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
  private func compiledLocalTarget() -> (any EvaluableSchema)? {
    guard referenceURI.isPlainPointerFragment, !context.hasPointerLikeAnchors else { return nil }
    let url = resource.url.absoluteString
    // Metaschemas are loaded separately, even for references inside them.
    guard url.hasPrefix("http"), url != context.dialect.rawValue else { return nil }

    var root = context.schemaCache[url]?.schema
    if root == nil, let location = context.identifierRegistry[resource.url] {
      root = context.documentCache[location.document]?
        .compiledSchema(at: location.pointer, baseURI: location.document)
    }
    return root?.compiledSchema(at: JSONPointer(from: referenceURI).path[...])
  }

  private func resolveURL() throws -> Resolution {
    guard let refURL = URL(string: referenceURI, relativeTo: baseURI)?.absoluteURL else {
      throw ReferenceResolverError.invalidReferenceURI(referenceURI)
    }

    var schema = try context.referenceTarget(for: refURL) ?? self.schema(for: refURL)
    let target: InitialTarget
    if schema.context.sharesStorage(with: context) {
      schema = context.cacheReferenceTarget(schema, for: refURL)
      target = .local(BorrowedSchema(schema: schema.schema))
    } else {
      target = .external(schema)
    }

    var dynamicAnchor: DynamicAnchorReference?
    if let name = refURL.fragment, !name.isEmpty {
      // Use the resolved target's resource so retrieval aliases use the
      // canonical `$dynamicAnchor` registrations too.
      dynamicAnchor = DynamicAnchorReference(
        name: name,
        resource: (schema.schema as? ObjectSchema)?.uri.withoutFragment
          ?? refURL.withoutFragment ?? refURL
      )
    }

    return Resolution(
      target: target,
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
    let uri = (schema.schema as? ObjectSchema)?.uri.absoluteString ?? referenceURL.absoluteString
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
        if let uri = (baseSchema.schema as? ObjectSchema)?.uri,
          var components = URLComponents(url: uri, resolvingAgainstBaseURL: true)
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

    guard let objectSchema = schema.schema as? ObjectSchema else { return nil }
    let path = adjustedPointer.path
    if schema.context.sharesStorage(with: context),
      schema.location.path.count + path.count == pointer.path.count,
      let compiled = objectSchema.compiledSchema(at: path[...])
    {
      return Schema(schema: compiled, context: context)
    }

    var subRawSchema = JSONValue.object(objectSchema.schemaValue)
    var targetBaseURI = objectSchema.uri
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
}
