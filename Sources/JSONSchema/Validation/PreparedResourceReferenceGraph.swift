import Foundation

/// A bounded first multi-resource admission path. Discover references in the
/// actual compiled evaluator, resolve them using the existing preparation
/// catalog, and freeze the resulting targets. Never retrieve network resources.
/// Bind initial targets and every reachable dynamic-scope target before
/// evaluation. Bundled meta-schemas own independent prepared catalogs;
/// uncertified graphs keep the legacy path.
enum PreparedResourceReferenceGraph {
  private struct ScopeSource: Hashable {
    let identity: PreparedResourceIdentity
    let resource: URL
    let document: URL
  }

  private struct DynamicNode: Hashable {
    let identity: PreparedResourceIdentity
    let baseURI: URL
    let pointer: JSONPointer
  }

  private struct ResourceVisit: Hashable {
    let identity: PreparedResourceIdentity
    let url: URL
  }

  private struct ScopedAnchor: Hashable {
    let identity: PreparedResourceIdentity
    let key: Context.DynamicTargetKey
  }

  static func prepare(
    schema: Schema,
    baseURI: URL,
    remoteSchemas: [String: JSONValue]
  ) -> PreparedDiagnosticGraph? {
    guard let root = schema.schema as? ObjectSchema,
      let raw = schema.rawSchema.object,
      ObjectSchema.canPrepareRootIdentity(
        schemaValue: raw,
        location: root.location,
        context: schema.context,
        processedURI: root.uri,
        supportsResourceURI: isSupportedResource
      ),
      let rootURI = root.uri?.withoutFragment,
      isSupportedResource(rootURI),
      remoteSchemas.count <= 128
    else { return nil }

    // The legacy root is kept unchanged if any edge fails certification.
    guard
      let isolated = try? Schema(
        rawSchema: schema.rawSchema,
        context: .init(
          dialect: schema.context.dialect,
          remoteSchema: remoteSchemas,
          formatValidators: [],
          preparesDecisionPlan: false,
          collectsResourceIdentities: true,
          preparesDiagnosticLocations: true
        ),
        baseURI: baseURI
      )
    else { return nil }
    // Validator has already indexed its supplied documents. Copy only that
    // metadata value; do not repeat resource indexing or share a mutable cache.
    isolated.context.importPreparedResourceCatalog(from: schema.context)

    // Seed only a resource with verified physical identity. Retrieval aliases
    // stay on the ordinary resolver path, including their canonical IDs.
    guard let rootIdentity = isolated.context.preparedResourceIdentity,
      let rootResource = isolated.context.resourceLocation(for: rootURI),
      rootResource.identifier.pointer.isRoot,
      rootResource.identifier.dialect == isolated.context.dialect,
      rootResource.document?.rawSchema == isolated.rawSchema,
      !isolated.context.isAmbiguousResource(rootURI)
    else { return nil }
    isolated.context.cacheSchema(isolated, at: rootURI.absoluteString)

    var pending = [isolated]
    var visitedResources = Set<ResourceVisit>()
    var contexts: [PreparedResourceIdentity: Context] = [rootIdentity: isolated.context]
    var contextOrder: [PreparedResourceIdentity: Int] = [rootIdentity: 0]
    var bundledContexts = Set<PreparedResourceIdentity>()
    var bundledRoots: [PreparedResourceIdentity: Schema] = [:]
    var bindings: [PreparedResourceIdentity: PreparedDiagnosticBindings] = [rootIdentity: .init()]
    var targets: [Int: Schema] = [:]
    var nodeCount = 0
    var scopeSources = Set<ScopeSource>()
    var explicitAnchors = Set<ScopedAnchor>()
    var boundDynamicNodes: [DynamicNode: Schema] = [:]
    var usesDynamicScopes = false

    // Compiling a newly discovered dynamic target can introduce further
    // ordinary references and scope entries. Drain this finite worklist
    // until every reachable target has been bound.
    while true {
      while let node = pending.popLast() {
        nodeCount += 1
        guard nodeCount <= 4_096,
          let identity = node.context.preparedResourceIdentity,
          contexts[identity] != nil
        else { return nil }
        guard let object = node.schema as? ObjectSchema else { continue }
        let resource = object.uri?.withoutFragment ?? node.documentURL
        guard
          isSupportedResource(resource)
            || (bundledContexts.contains(identity) && isBundledResource(resource)),
          !node.context.isAmbiguousResource(resource)
        else { return nil }
        visitedResources.insert(.init(identity: identity, url: resource))
        scopeSources.insert(
          .init(identity: identity, resource: resource, document: node.documentURL)
        )
        if let anchor = object.dynamicAnchorInfo {
          usesDynamicScopes = true
          explicitAnchors.insert(
            .init(
              identity: identity,
              key: .init(
                document: node.documentURL,
                pointer: node.location,
                baseURI: anchor.baseURI
              )
            )
          )
        }

        // Only declared standard dialects are eligible; custom vocabulary
        // loading and meta-schema override semantics remain on the legacy path.
        if let declaration = node.rawSchema.object?["$schema"] {
          guard let uri = declaration.string, Dialect(uri: uri) == node.context.dialect,
            node.context.remoteSchemaStorage[uri] == nil
          else { return nil }
        }

        for step in object.keywordSteps {
          pending.append(contentsOf: step.invocation.diagnosticChildren)
          guard case .reference(let reference) = step.invocation else { continue }
          guard reference is Keywords.Reference || reference is Keywords.DynamicReference,
            let referenceText = reference.value.string,
            let url = URL(string: referenceText, relativeTo: reference.context.uri)?.absoluteURL,
            let resourceURI = url.withoutFragment,
            isSupportedResource(resourceURI) || isBundledResource(resourceURI),
            !node.context.isAmbiguousResource(resourceURI)
          else { return nil }
          if reference is Keywords.DynamicReference { usesDynamicScopes = true }
          if bindings[identity]?.referenceIDs[url] != nil { continue }
          guard targets.count < 128 else { return nil }

          let resolver = ReferenceResolver(
            context: reference.context.context,
            referenceURI: referenceText,
            location: reference.context.location,
            baseURI: reference.context.uri,
            preparesExternalMetaSchemas: true
          )
          // The 2020-12 bundled root contains a dynamic self-reference
          // to #meta. The legacy resolver loads a fresh initial meta-schema,
          // then selects the outermost anchor from the SOURCE resource
          // scope. Every evaluation of this keyword enters that resource,
          // so the source's verified root is a sufficient bookend witness.
          // Do not recursively instantiate identical meta contexts.
          let resolved: Schema?
          if reference is Keywords.DynamicReference,
            bundledContexts.contains(identity),
            isBundledResource(resourceURI),
            resourceURI == reference.context.uri.withoutFragment,
            url.fragment == "meta",
            let root = bundledRoots[identity],
            root.location.isRoot,
            (root.schema as? ObjectSchema)?.uri?.withoutFragment == resourceURI,
            let anchor = node.context.documentDynamicAnchors[resourceURI]?["meta"],
            anchor.pointer.isRoot, anchor.baseURI == resourceURI
          {
            resolved = root
          } else {
            resolved = try? resolver.resolveSchema(isDynamic: false)
          }
          // Unresolved or ambiguous targets defer to the legacy evaluator.
          // A later resource could register an identifier that was not visible
          // at the first attempted resolution; never freeze such a failure here.
          guard let target = resolved,
            let targetIdentity = target.context.preparedResourceIdentity,
            !target.context.isAmbiguousResource(resourceURI),
            let physical =
              target.context.resourceLocation(for: resourceURI)?.document
              ?? target.context.documentCache[resourceURI],
            physical.value(at: target.location) == target.rawSchema
          else { return nil }

          if targetIdentity != identity {
            // Only bundled meta-schema resolution may create a new context.
            // All supplied documents share their own source catalog.
            guard isBundledResource(resourceURI), contexts.count < 8 else { return nil }
            if contexts[targetIdentity] == nil {
              contextOrder[targetIdentity] = contexts.count
              contexts[targetIdentity] = target.context
              bundledContexts.insert(targetIdentity)
              if target.location.isRoot,
                (target.schema as? ObjectSchema)?.uri?.withoutFragment == resourceURI
              {
                bundledRoots[targetIdentity] = target
                // A freshly loaded bundled root is already the physical root
                // the resolver would compile for a local pointer. Publish it
                // only in this isolated preparation registry (which is drained
                // at graph freeze), instead of compiling the entire root again.
                if let rootResource = target.context.resourceLocation(for: resourceURI),
                  rootResource.identifier.pointer.isRoot,
                  rootResource.identifier.document == target.documentURL,
                  rootResource.identifier.dialect == target.context.dialect,
                  rootResource.document?.rawSchema == target.rawSchema
                {
                  target.context.cacheSchema(target, at: resourceURI.absoluteString)
                }
              }
              bindings[targetIdentity] = .init()
            }
          }
          // URLs are scoped to the catalog that resolved them. Do not
          // conflate pointers in different physical documents or contexts.
          let index = targets.count
          bindings[identity, default: .init()].referenceIDs[url] = index
          targets[index] = target
          pending.append(target)
          visitedResources.insert(.init(identity: targetIdentity, url: resourceURI))
        }
      }

      // Even an anchor in an unused definition can be visible from an
      // entered resource. Its physical document is the one used by the
      // legacy resource scope for that particular compiled node.
      let anchors = contexts.mapValues { $0.documentDynamicAnchors }
      var keys = explicitAnchors
      for source in scopeSources {
        for anchor in (anchors[source.identity]?[source.resource] ?? [:]).values {
          keys.insert(
            .init(
              identity: source.identity,
              key: .init(
                document: source.document,
                pointer: anchor.pointer,
                baseURI: anchor.baseURI
              )
            )
          )
        }
      }
      if !keys.isEmpty { usesDynamicScopes = true }
      guard keys.count <= 128 else { return nil }
      let unbound = keys.filter { bindings[$0.identity]?.dynamicTargets[$0.key] == nil }
        .sorted {
          (
            contextOrder[$0.identity] ?? 0, $0.key.document.absoluteString,
            $0.key.pointer.jsonPointerString, $0.key.baseURI.absoluteString
          )
            < (
              contextOrder[$1.identity] ?? 0, $1.key.document.absoluteString,
              $1.key.pointer.jsonPointerString, $1.key.baseURI.absoluteString
            )
        }
      if unbound.isEmpty { break }
      let documents = contexts.mapValues { $0.documentCache }
      for scoped in unbound {
        let identity = scoped.identity
        let key = scoped.key
        guard let context = contexts[identity],
          let raw = documents[identity]?[key.document]?.value(at: key.pointer),
          let resource = key.baseURI.withoutFragment,
          isSupportedResource(resource)
            || (bundledContexts.contains(identity) && isBundledResource(resource)),
          !context.isAmbiguousResource(resource)
        else { return nil }
        let nodeKey = DynamicNode(identity: identity, baseURI: key.baseURI, pointer: key.pointer)
        // Different retrieval aliases can resolve the same physical anchor.
        // With an identical raw value and constructor base/pointer, the
        // legacy resolver would compile an equivalent target. Retain it once.
        if let existing = boundDynamicNodes[nodeKey] {
          guard existing.rawSchema == raw else { return nil }
          bindings[identity, default: .init()].dynamicTargets[key] = existing
          continue
        }

        func matchesCompilation(_ candidate: Schema) -> Bool {
          candidate.context.preparedResourceIdentity == identity
            && key.baseURI.fragment == nil
            && candidate.documentURL == key.baseURI
            && candidate.location.isRoot
            && candidate.location == key.pointer
            && candidate.context.dialect == .draft2020_12
            && candidate.rawSchema == raw
            && (candidate.schema as? ObjectSchema)?.uri == key.baseURI
        }
        // An initial reference target may already have been constructed from
        // this exact document, base, pointer and dialect. Reuse it instead of
        // rebuilding another copy of its applicator tree.
        if let existing = matchesCompilation(isolated)
          ? isolated : targets.values.first(where: matchesCompilation)
        {
          boundDynamicNodes[nodeKey] = existing
          bindings[identity, default: .init()].dynamicTargets[key] = existing
          continue
        }

        guard
          let target = try? Schema(
            rawSchema: raw,
            location: key.pointer,
            context: context.scoped(to: .draft2020_12),
            baseURI: key.baseURI
          ),
          target.context.dialect == .draft2020_12,
          target.context.sharesStorage(with: context)
        else { return nil }
        // Relative identifiers can rebase when a detached anchor target is
        // reconstructed by the legacy resolver. Do not freeze a new resource
        // in that case until its identity can be certified independently.
        let targetResource =
          (target.schema as? ObjectSchema)?.uri?.withoutFragment
          ?? target.documentURL
        guard targetResource == resource else { return nil }
        boundDynamicNodes[nodeKey] = target
        bindings[identity, default: .init()].dynamicTargets[key] = target
        pending.append(target)
      }
    }

    for context in contexts.values { context.finishCollectingResourceIdentities() }
    guard !targets.isEmpty,
      visitedResources.allSatisfy({ contexts[$0.identity]?.isAmbiguousResource($0.url) == false })
    else { return nil }

    return PreparedDiagnosticGraph(
      root: isolated,
      targets: targets,
      bindings: bindings,
      usesDynamicScopes: usesDynamicScopes
    )
  }

  private static func isBundledResource(_ url: URL) -> Bool {
    url.fragment == nil && Dialect(uri: url.absoluteString) != nil
  }

  /// This checks identity syntax only. Resolution never downloads or reads
  /// a file: every admitted target is verified against the supplied catalog.
  private static func isSupportedResource(_ url: URL) -> Bool {
    guard url.fragment == nil, Dialect(uri: url.absoluteString) == nil else { return false }
    switch url.scheme {
    case "http", "https":
      return url.host != nil && url.query == nil
    case "urn":
      return !url.absoluteString.dropFirst(4).isEmpty
    case "file":
      return url.isFileURL && url.path.hasPrefix("/")
    default:
      return false
    }
  }
}
