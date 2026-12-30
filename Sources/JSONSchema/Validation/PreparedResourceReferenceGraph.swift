import Foundation

/// A bounded first multi-resource admission path. Discover references in the
/// actual compiled evaluator, resolve them using the existing preparation
/// catalog, and freeze the resulting targets. Never retrieve network resources.
/// Bind initial targets and every reachable dynamic-scope target before
/// evaluation. Uncertified resource graphs and bundled meta-schemas keep
/// the legacy path.
enum PreparedResourceReferenceGraph {
  private struct ScopeSource: Hashable {
    let resource: URL
    let document: URL
  }

  private struct DynamicNode: Hashable {
    let baseURI: URL
    let pointer: JSONPointer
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
    guard let rootResource = isolated.context.resourceLocation(for: rootURI),
      rootResource.identifier.pointer.isRoot,
      rootResource.identifier.dialect == isolated.context.dialect,
      rootResource.document?.rawSchema == isolated.rawSchema,
      !isolated.context.isAmbiguousResource(rootURI)
    else { return nil }
    isolated.context.cacheSchema(isolated, at: rootURI.absoluteString)

    var pending = [isolated]
    var visitedResources = Set<URL>()
    var references: [URL: Int] = [:]
    var targets: [Int: Schema] = [:]
    var nodeCount = 0
    var scopeSources = Set<ScopeSource>()
    var explicitAnchors = Set<Context.DynamicTargetKey>()
    var dynamicTargets: [Context.DynamicTargetKey: Schema] = [:]
    var boundDynamicNodes: [DynamicNode: Schema] = [:]
    var usesDynamicScopes = false

    // Compiling a newly discovered dynamic target can introduce further
    // ordinary references and scope entries. Drain this finite worklist
    // until every reachable target has been bound.
    while true {
      while let node = pending.popLast() {
        nodeCount += 1
        guard nodeCount <= 4_096, node.context.sharesStorage(with: isolated.context)
        else { return nil }
        guard let object = node.schema as? ObjectSchema else { continue }
        let resource = object.uri?.withoutFragment ?? node.documentURL
        guard isSupportedResource(resource),
          !isolated.context.isAmbiguousResource(resource)
        else { return nil }
        visitedResources.insert(resource)
        scopeSources.insert(.init(resource: resource, document: node.documentURL))
        if let anchor = object.dynamicAnchorInfo {
          usesDynamicScopes = true
          explicitAnchors.insert(
            .init(
              document: node.documentURL,
              pointer: node.location,
              baseURI: anchor.baseURI
            )
          )
        }

        // Only declared standard dialects are eligible; custom vocabulary
        // loading and meta-schema override semantics remain on the legacy path.
        if let declaration = node.rawSchema.object?["$schema"] {
          guard let uri = declaration.string, Dialect(uri: uri) == node.context.dialect,
            remoteSchemas[uri] == nil
          else { return nil }
        }

        for step in object.keywordSteps {
          pending.append(contentsOf: step.invocation.diagnosticChildren)
          guard case .reference(let reference) = step.invocation else { continue }
          guard reference is Keywords.Reference || reference is Keywords.DynamicReference,
            let referenceText = reference.value.string,
            let url = URL(string: referenceText, relativeTo: reference.context.uri)?.absoluteURL,
            let resourceURI = url.withoutFragment,
            isSupportedResource(resourceURI),
            !isolated.context.isAmbiguousResource(resourceURI)
          else { return nil }
          if reference is Keywords.DynamicReference { usesDynamicScopes = true }
          if references[url] != nil { continue }
          guard references.count < 128 else { return nil }

          let resolver = ReferenceResolver(
            context: reference.context.context,
            referenceURI: referenceText,
            location: reference.context.location,
            baseURI: reference.context.uri
          )
          // Unresolved or ambiguous targets defer to the legacy evaluator.
          // A later resource could register an identifier that was not visible
          // at the first attempted resolution; never freeze such a failure here.
          guard let target = try? resolver.resolveSchema(isDynamic: false),
            target.context.sharesStorage(with: isolated.context),
            !isolated.context.isAmbiguousResource(resourceURI),
            let physical =
              isolated.context.resourceLocation(for: resourceURI)?.document
              ?? isolated.context.documentCache[resourceURI],
            physical.value(at: target.location) == target.rawSchema
          else { return nil }

          // A URL identifies one resolved edge in this single shared catalog.
          // Retain it separately rather than coalescing pointers from different
          // physical documents or resource dialects.
          let index = targets.count
          references[url] = index
          targets[index] = target
          pending.append(target)
          visitedResources.insert(resourceURI)
        }
      }

      // Even an anchor in an unused definition can be visible from an
      // entered resource. Its physical document is the one used by the
      // legacy resource scope for that particular compiled node.
      let anchors = isolated.context.documentDynamicAnchors
      var keys = explicitAnchors
      for source in scopeSources {
        for anchor in (anchors[source.resource] ?? [:]).values {
          keys.insert(
            .init(
              document: source.document,
              pointer: anchor.pointer,
              baseURI: anchor.baseURI
            )
          )
        }
      }
      if !keys.isEmpty { usesDynamicScopes = true }
      guard keys.count <= 128 else { return nil }
      let unbound = keys.filter { dynamicTargets[$0] == nil }
        .sorted {
          ($0.document.absoluteString, $0.pointer.jsonPointerString, $0.baseURI.absoluteString)
            < ($1.document.absoluteString, $1.pointer.jsonPointerString, $1.baseURI.absoluteString)
        }
      if unbound.isEmpty { break }
      let documents = isolated.context.documentCache
      for key in unbound {
        guard let raw = documents[key.document]?.value(at: key.pointer),
          let resource = key.baseURI.withoutFragment,
          isSupportedResource(resource),
          !isolated.context.isAmbiguousResource(resource)
        else { return nil }
        let nodeKey = DynamicNode(baseURI: key.baseURI, pointer: key.pointer)
        // Different retrieval aliases can resolve the same physical anchor.
        // With an identical raw value and constructor base/pointer, the
        // legacy resolver would compile an equivalent target. Retain it once.
        if let existing = boundDynamicNodes[nodeKey] {
          guard existing.rawSchema == raw else { return nil }
          dynamicTargets[key] = existing
          continue
        }

        func matchesCompilation(_ candidate: Schema) -> Bool {
          key.baseURI.fragment == nil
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
          dynamicTargets[key] = existing
          continue
        }

        guard
          let target = try? Schema(
            rawSchema: raw,
            location: key.pointer,
            context: isolated.context.scoped(to: .draft2020_12),
            baseURI: key.baseURI
          ),
          target.context.dialect == .draft2020_12,
          target.context.sharesStorage(with: isolated.context)
        else { return nil }
        // Relative identifiers can rebase when a detached anchor target is
        // reconstructed by the legacy resolver. Do not freeze a new resource
        // in that case until its identity can be certified independently.
        let targetResource =
          (target.schema as? ObjectSchema)?.uri?.withoutFragment
          ?? target.documentURL
        guard targetResource == resource else { return nil }
        boundDynamicNodes[nodeKey] = target
        dynamicTargets[key] = target
        pending.append(target)
      }
    }

    isolated.context.finishCollectingResourceIdentities()
    guard !references.isEmpty,
      visitedResources.allSatisfy({ !isolated.context.isAmbiguousResource($0) })
    else { return nil }

    return PreparedDiagnosticGraph(
      root: isolated,
      targets: targets,
      referenceIDs: references,
      dynamicTargets: dynamicTargets,
      usesDynamicScopes: usesDynamicScopes
    )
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
