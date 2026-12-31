import Foundation
import OrderedCollections

protocol ReferenceKeyword: CoreKeyword {
  func validate(
    _ input: JSONValue,
    at instanceLocation: JSONPointer,
    using annotations: inout AnnotationContainer,
    with context: Context,
    baseURI: URL?
  ) throws(ValidationIssue)
}

extension ReferenceKeyword {
  /// A loop has no outcome, so it must not count as a failure that `not` could turn into success.
  fileprivate func infiniteLoop(at instanceLocation: JSONPointer) -> ValidationIssue {
    .evaluationFailed(errors: [
      ValidationError(
        keyword: Self.name,
        message:
          "Cannot evaluate '\(Self.name)': '\(value.string ?? "")' is an infinite reference loop",
        keywordLocation: context.location,
        absoluteKeywordLocation: context.absoluteKeywordLocation(),
        instanceLocation: instanceLocation
      )
    ])
  }
}

extension Keywords {
  package struct Reference: ReferenceKeyword {
    package static let name = "$ref"

    package let value: JSONValue
    package let context: KeywordContext
    private let referenceURI: String
    private let resolver: ReferenceResolver

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.referenceURI = value.string ?? ""
      self.resolver = ReferenceResolver(
        context: context.context,
        referenceURI: referenceURI,
        location: context.location,
        baseURI: context.uri
      )
    }

    func validate(
      _ input: JSONValue,
      at instanceLocation: JSONPointer,
      using annotations: inout AnnotationContainer,
      with context: Context,
      baseURI: URL?
    ) throws(ValidationIssue) {
      let schema: Schema
      do {
        schema = try resolver.resolveSchema(isDynamic: false, escaping: false)
      } catch let error as ValidationIssue {
        throw error
      } catch let error as ReferenceResolverError {
        throw .invalidReference(error.description)
      } catch {
        throw .invalidReference("Unable to resolve schema -- \(error)")
      }

      var refAnnotations = AnnotationContainer()
      let followed = Context.followingReference(to: schema, at: instanceLocation) {
        SchemaEvaluation.withReferenceKeyword(Self.name) {
          schema.validate(input, at: instanceLocation, annotations: &refAnnotations)
        }
      }
      guard let result = followed else {
        throw infiniteLoop(at: instanceLocation)
      }
      if let evaluationErrors = result.evaluationErrors, !evaluationErrors.isEmpty {
        throw .evaluationFailed(
          errors: evaluationErrors.map {
            $0.prefixedKeywordLocation(with: self.context.location, removingBase: schema.location)
          }
        )
      }
      if !result.isValid {
        let prefixedErrors =
          result.errors?
          .map {
            $0.prefixedKeywordLocation(with: self.context.location, removingBase: schema.location)
          } ?? []
        throw ValidationIssue.referenceValidationFailure(
          ref: referenceURI,
          errors: prefixedErrors
        )
      }
      annotations.merge(refAnnotations)
    }
  }

  package struct DynamicReference: ReferenceKeyword {
    package static let name = "$dynamicRef"

    package let value: JSONValue
    package let context: KeywordContext
    private let referenceURI: String
    private let resolver: ReferenceResolver

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.referenceURI = value.string ?? ""
      self.resolver = ReferenceResolver(
        context: context.context,
        referenceURI: referenceURI,
        location: context.location,
        baseURI: context.uri
      )
    }

    func validate(
      _ input: JSONValue,
      at instanceLocation: JSONPointer,
      using annotations: inout AnnotationContainer,
      with context: Context,
      baseURI: URL?
    ) throws(ValidationIssue) {
      let schema: Schema
      do {
        schema = try resolver.resolveSchema(isDynamic: true, escaping: false)
      } catch let error as ValidationIssue {
        throw error
      } catch let error as ReferenceResolverError {
        throw .invalidReference(error.description)
      } catch {
        throw .invalidReference("Unable to resolve schema -- \(error)")
      }

      var refAnnotations = AnnotationContainer()
      let followed = Context.followingReference(to: schema, at: instanceLocation) {
        SchemaEvaluation.withReferenceKeyword(Self.name) {
          schema.validate(input, at: instanceLocation, annotations: &refAnnotations)
        }
      }
      guard let result = followed else {
        throw infiniteLoop(at: instanceLocation)
      }
      if let evaluationErrors = result.evaluationErrors, !evaluationErrors.isEmpty {
        throw .evaluationFailed(
          errors: evaluationErrors.map {
            $0.prefixedKeywordLocation(with: self.context.location, removingBase: schema.location)
          }
        )
      }
      if !result.isValid {
        let prefixedErrors =
          result.errors?
          .map {
            $0.prefixedKeywordLocation(with: self.context.location, removingBase: schema.location)
          } ?? []
        throw ValidationIssue.referenceValidationFailure(
          ref: referenceURI,
          errors: prefixedErrors
        )
      }
      annotations.merge(refAnnotations)
    }
  }
}

extension URL {
  /// Returns the URL without the fragment part (everything before the `#`)
  var withoutFragment: URL? {
    var components = URLComponents(url: self, resolvingAgainstBaseURL: true)
    components?.fragment = nil  // Remove the fragment part
    return components?.url  // Rebuild the URL without the fragment
  }
}

enum ReferenceResolverError: Error, CustomStringConvertible {
  case invalidReferenceURI(String)
  case metaSchemaLoadFailed(Error)
  case unresolvedReference(URL)
  case ambiguousResource(URL)

  var description: String {
    switch self {
    case .invalidReferenceURI(let uri):
      return "Invalid reference URI: \(uri)"
    case .metaSchemaLoadFailed(let error):
      return "Failed to load metaschema: \(error)"
    case .unresolvedReference(let url):
      return "Unable to resolve $ref '\(url.absoluteString)'"
    case .ambiguousResource(let url):
      return "Ambiguous schema resource ID '\(url.absoluteString)'"
    }
  }
}

struct ReferenceResolver {
  let context: Context
  let referenceURI: String
  let location: JSONPointer
  let baseURI: URL
  private enum InitialTarget: Sendable {
    // Local graphs are owned by storage, never by a resolver they may contain.
    case local(URL)
    // Metaschemas have independent contexts and cannot contain this resolver.
    case external(Schema)
  }

  private enum URLPreparation: Sendable {
    case prepared(URL?)
    case deferred
  }

  private struct State: Sendable {
    var deferredURL: URL?
    var target: InitialTarget?
  }

  private let state: LockIsolated<State>?
  private let urlPreparation: URLPreparation
  private let preparesExternalMetaSchemas: Bool

  init(
    context: Context,
    referenceURI: String,
    location: JSONPointer,
    baseURI: URL,
    preparesExternalMetaSchemas: Bool = false
  ) {
    self.context = context
    self.state = context.isIsolatedDiagnosticPreparation ? nil : LockIsolated(State())
    self.referenceURI = referenceURI
    self.location = location
    self.baseURI = baseURI
    self.preparesExternalMetaSchemas = preparesExternalMetaSchemas
    // Explicit compilation pays for immutable URI resolution once and can
    // validate without URL-cache reads. Legacy Schema preserves its cheap
    // construction: unused references need no Foundation URL allocation.
    self.urlPreparation =
      context.hasFrozenConfiguration
      ? .prepared(URL(string: referenceURI, relativeTo: baseURI)?.absoluteURL)
      : .deferred
  }

  private func referenceURL() throws -> URL {
    // Invalid URIs are still diagnosed only if evaluation reaches them.
    switch urlPreparation {
    case .prepared(let url):
      guard let url else { throw ReferenceResolverError.invalidReferenceURI(referenceURI) }
      return url
    case .deferred:
      if let cached = state?.read({ $0.deferredURL }) { return cached }
      guard let url = URL(string: referenceURI, relativeTo: baseURI)?.absoluteURL else {
        throw ReferenceResolverError.invalidReferenceURI(referenceURI)
      }
      state?.withLock { $0.deferredURL = url }
      return url
    }
  }

  // `escaping: false` is for targets used only during the current evaluation. The
  // evaluation's root already keeps the context storage alive, so the target does not need an
  // owning context, which would allocate on every use.
  func resolveSchema(isDynamic: Bool, escaping: Bool = true) throws -> Schema {
    let refURL = try referenceURL()

    // A certified reference graph binds initial targets during preparation.
    // Dynamic overrides below still depend on this invocation's scope.
    let frozen = context.isFrozenDiagnosticEvaluation
    let schema =
      try frozen
      ? context.frozenReference(for: refURL)
      : initialTarget(for: refURL, escaping: escaping)

    if frozen {
      // Bookending is an immutable relationship between the initially bound
      // reference and its target resource. Do not normalize URLs at runtime.
      guard isDynamic, let fragment = context.frozenDynamicBookend(for: refURL),
        let entry = context.dynamicAnchor(named: fragment)
      else { return schema }
      let key = Context.DynamicTargetKey(
        document: entry.document,
        pointer: entry.pointer,
        baseURI: entry.baseURI
      )
      guard let target = context.frozenDynamicTarget(for: key) else {
        throw ReferenceResolverError.unresolvedReference(refURL)
      }
      return target
    }

    if isDynamic, let fragment = refURL.fragment, !fragment.isEmpty {
      // Per JSON Schema 2020-12 §8.2.3.2, a `$dynamicRef` only triggers
      // dynamic-scope traversal if the reference's INITIAL TARGET resource
      // (the resource that `$dynamicRef` would land in when treated as a
      // regular `$ref`) also defines a matching `$dynamicAnchor`
      // ("bookending"). If not, the reference behaves like a regular `$ref`
      // to a same-named `$anchor`.
      //
      // Check the resolved target's resource so retrieval aliases use the
      // canonical `$dynamicAnchor` registrations too.
      let targetResourceURL =
        (schema.schema as? ObjectSchema)?.uri?.withoutFragment ?? refURL.withoutFragment ?? refURL
      let isBookended = context.documentDynamicAnchors[targetResourceURL]?[fragment] != nil
      if isBookended {
        for scope in context.dynamicScopes {
          if let entry = scope[fragment] {
            // Dynamic targets are compiled once per anchor, not once per evaluation.
            let key = Context.DynamicTargetKey(
              document: entry.document,
              pointer: entry.pointer,
              baseURI: entry.baseURI
            )
            if let cached = context.dynamicTarget(for: key) {
              return escaping ? cached.retainingContext() : cached
            }
            guard let document = context.documentCache[entry.document],
              let raw = document.value(at: entry.pointer)
            else {
              break
            }
            let target = try Schema(
              rawSchema: raw,
              location: entry.pointer,
              context: context.scoped(to: .draft2020_12),
              baseURI: entry.baseURI
            )
            let published = context.cacheDynamicTarget(target, for: key)
            return escaping ? published.retainingContext() : published
          }
        }
      }
    }

    return schema
  }

  private func initialTarget(for refURL: URL, escaping: Bool) throws -> Schema {
    if let target = state?.read({ $0.target }) {
      return schema(resolving: target, escaping: escaping)
    }

    // Compile outside the lock, which must never be held while building a schema graph. Racing
    // resolvers may each compile; the first target published wins and all callers agree on it.
    let fresh = try context.referenceTarget(for: refURL) ?? self.schema(for: refURL)
    let isLocal = fresh.context.sharesStorage(with: context)
    let initial: Schema = isLocal ? context.cacheReferenceTarget(fresh, for: refURL) : fresh
    // An isolated graph binder resolves edges before the schema can escape.
    // It uses the preparation catalog but allocates no mutable resolver cache.
    guard let state else { return escaping ? initial.retainingContext() : initial }
    let target: InitialTarget = isLocal ? .local(refURL) : .external(initial)
    let published = state.withLock { (state) -> InitialTarget? in
      if let existing = state.target { return existing }
      state.target = target
      return nil
    }
    if let published {
      return schema(resolving: published, escaping: escaping)
    }
    return escaping ? initial.retainingContext() : initial
  }

  private func schema(resolving target: InitialTarget, escaping: Bool) -> Schema {
    switch target {
    case .local(let key):
      let local = context.referenceTarget(for: key)!
      return escaping ? local.retainingContext() : local
    case .external(let schema):
      return schema
    }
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
    let metaDialect = Dialect(uri: referenceURL.absoluteString)
    // Unconditional bundled meta-schemas need no registry lookup.
    if let metaDialect, !metaDialect.metaSchemaReferencesItself {
      return try loadMetaSchema(metaDialect)
    }
    let initial = context.initialResourceLookup(for: referenceURL)
    // Draft 7 can refer to its own loaded meta-schema; derive that exception
    // from the same registry snapshot as the following resolution choice.
    if let metaDialect, !initial.hasLocalIdentifier {
      return try loadMetaSchema(metaDialect)
    }

    switch initial.target {
    case .ambiguous:
      throw ReferenceResolverError.ambiguousResource(referenceURL)
    case .cached(let schema):
      return schema
    case .identified(let resource):
      return try compileLocatedResource(resource, for: referenceURL)
    case .notFound:
      break
    }

    if let remote = try loadRemoteSchema(for: referenceURL) { return remote }
    if let workaround = try resolveURNWorkaround(for: referenceURL) { return workaround }
    throw ReferenceResolverError.unresolvedReference(referenceURL)
  }

  private func loadMetaSchema(_ dialect: Dialect) throws -> Schema {
    do {
      return try dialect.loadMetaSchema(preparingDiagnostics: preparesExternalMetaSchemas)
    } catch {
      throw ReferenceResolverError.metaSchemaLoadFailed(error)
    }
  }

  private func compileLocatedResource(
    _ resource: ResourceCatalog.ResourceLocation,
    for referenceURL: URL
  ) throws -> Schema {
    let identifierLocation = resource.identifier
    guard let value = resource.document?.value(at: identifierLocation.pointer) else {
      throw ReferenceResolverError.unresolvedReference(referenceURL)
    }
    let schema = try Schema(
      rawSchema: value,
      location: identifierLocation.pointer,
      context: context.scoped(to: identifierLocation.dialect),
      baseURI: identifierLocation.document
    )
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
      context: context.independentDocumentScope(),
      baseURI: referenceURL
    )
    let uri = (schema.schema as? ObjectSchema)?.uri?.absoluteString ?? referenceURL.absoluteString
    context.cacheSchema(schema, at: uri)
    context.cacheSchema(schema, at: referenceURL.absoluteString)
    return schema
  }

  private func resolveURNWorkaround(for referenceURL: URL) throws -> Schema? {
    guard referenceURL.scheme == "urn",
      referenceURI.hasPrefix("#") || referenceURI.hasPrefix(baseURI.absoluteString)
    else { return nil }
    guard let resource = context.resourceLocation(for: baseURI) else {
      throw ReferenceResolverError.unresolvedReference(referenceURL)
    }
    return try compileLocatedResource(resource, for: referenceURL)
  }

  private func resolveFragmentOrAnchor(
    for referenceURL: URL,
    fragment: String?,
    in baseSchema: Schema
  ) throws -> Schema? {
    let anchors = targetContext(for: baseSchema).anchors
    if let anchorLocation = anchors[referenceURL] {
      return try resolveSchemaFragment(for: referenceURL, pointer: anchorLocation, in: baseSchema)
    }
    if let fragment, !fragment.isEmpty {
      guard fragment.hasPrefix("/") else {
        if let uri = (baseSchema.schema as? ObjectSchema)?.uri,
          var components = URLComponents(url: uri, resolvingAgainstBaseURL: true)
        {
          components.fragment = fragment
          if let canonicalURL = components.url, let anchorLocation = anchors[canonicalURL] {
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
    var subRawSchema = JSONValue.object(
      OrderedDictionary(
        uniqueKeysWithValues: objectSchema.schemaValue.map { ($0.key, $0.value) }
      )
    )
    var targetBaseURI = objectSchema.uri ?? referenceURL
    var targetContext = targetContext(for: schema)
    for (index, component) in adjustedPointer.path.enumerated() {
      guard let child = subRawSchema.value(at: JSONPointer(path: [component])) else { return nil }
      subRawSchema = child
      // The starting schema has already processed its ID; the target processes
      // its own ID during construction. Only intermediate resources need rebasing.
      if index < adjustedPointer.path.count - 1,
        let identifier = child.object?["$id"]?.string,
        let resource = URL(string: identifier, relativeTo: targetBaseURI)?.absoluteURL
      {
        if let dialect = Schema.declaredResourceDialect(
          in: child,
          isDocumentRoot: false,
          baseURI: targetBaseURI
        ) {
          targetContext = targetContext.scoped(to: dialect)
        }
        targetBaseURI = resource
      }
    }
    return try Schema(
      rawSchema: subRawSchema,
      location: pointer,
      context: targetContext,
      baseURI: targetBaseURI
    )
  }

  /// The context that holds `schema`'s anchors. A bundled meta-schema has its own context, so
  /// targets inside it keep the meta-schema's dialect and registries.
  private func targetContext(for schema: Schema) -> Context {
    // A cached schema may share this registry while having a different
    // resource dialect. Reconstructing its fragments must inherit that dialect.
    schema.context.sharesStorage(with: context)
      ? context.scoped(to: schema.context.dialect) : schema.context
  }
}
