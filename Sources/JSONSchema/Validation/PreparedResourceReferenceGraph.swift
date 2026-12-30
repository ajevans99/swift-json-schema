import Foundation

/// A bounded first multi-resource admission path. Discover references in the
/// actual compiled evaluator, resolve them using the existing preparation
/// catalog, and freeze the resulting targets. Never retrieve network resources.
/// This phase admits static references and standard dialects only; dynamic
/// bookends across resources and bundled meta-schemas keep the legacy path.
enum PreparedResourceReferenceGraph {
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
        processedURI: root.uri
      ),
      let rootURI = root.uri?.withoutFragment,
      isOrdinaryResource(rootURI),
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

    while let node = pending.popLast() {
      nodeCount += 1
      guard nodeCount <= 4_096, node.context.sharesStorage(with: isolated.context)
      else { return nil }
      guard let object = node.schema as? ObjectSchema else { continue }
      let resource = object.uri?.withoutFragment ?? node.documentURL
      guard isOrdinaryResource(resource),
        !isolated.context.isAmbiguousResource(resource),
        object.dynamicAnchorInfo == nil
      else { return nil }
      visitedResources.insert(resource)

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
        guard reference is Keywords.Reference,
          let referenceText = reference.value.string,
          let url = URL(string: referenceText, relativeTo: reference.context.uri)?.absoluteURL,
          let resourceURI = url.withoutFragment,
          isOrdinaryResource(resourceURI),
          !isolated.context.isAmbiguousResource(resourceURI)
        else { return nil }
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

    // Even an anchor hidden in an unused definition may affect the scope
    // chain when its containing resource is entered. Do not omit such scopes.
    isolated.context.finishCollectingResourceIdentities()
    let dynamicAnchors = isolated.context.documentDynamicAnchors
    guard !references.isEmpty,
      visitedResources.allSatisfy({ dynamicAnchors[$0]?.isEmpty != false }),
      visitedResources.allSatisfy({ !isolated.context.isAmbiguousResource($0) })
    else { return nil }

    return PreparedDiagnosticGraph(root: isolated, targets: targets, referenceIDs: references)
  }

  private static func isOrdinaryResource(_ url: URL) -> Bool {
    (url.scheme == "http" || url.scheme == "https")
      && url.host != nil && url.query == nil && url.fragment == nil
      && Dialect(uri: url.absoluteString) == nil
  }
}
