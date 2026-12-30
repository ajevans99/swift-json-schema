import Foundation

/// The complete evaluator can follow a finite graph of local JSON Pointer
/// targets even when its graph has cycles. Binding a target is not evaluating
/// it: recursion and nonprogressing loops are handled by invocation-local
/// reference frames, while unresolved references preserve their deferred errors.
///
/// This admission is deliberately narrower than the full reference grammar.
/// Embedded resource/dialect changes, dynamic anchors, named anchors and
/// external resources require their own frozen scope and resource model.
enum PreparedLocalReferenceGraph {
  static func prepare(schema: Schema, baseURI: URL) -> PreparedDiagnosticGraph? {
    guard let root = schema.schema as? ObjectSchema,
      let resourceURI = root.uri?.withoutFragment,
      let object = schema.rawSchema.object,
      resourceURI.scheme == "https" || resourceURI.scheme == "http",
      resourceURI.host != nil, resourceURI.query == nil,
      Dialect(uri: resourceURI.absoluteString) == nil,
      ObjectSchema.canPrepareRootIdentity(
        schemaValue: object,
        location: root.location,
        context: schema.context,
        processedURI: root.uri
      ),
      let references = localPointers(schema.rawSchema, resourceURI: resourceURI),
      !references.isEmpty
    else { return nil }

    // Never mutate the reusable root registry while attempting admission.
    // The isolated compiler uses the established resolver to assign all
    // concrete target identities before we build the immutable graph.
    guard
      let isolated = try? Schema(
        rawSchema: schema.rawSchema,
        context: .init(
          dialect: schema.context.dialect,
          remoteSchema: [:],
          formatValidators: [],
          preparesDecisionPlan: false,
          collectsResourceIdentities: true,
          preparesDiagnosticLocations: true
        ),
        baseURI: baseURI
      )
    else { return nil }

    isolated.context.preindexSuppliedDocuments()
    guard !isolated.context.isAmbiguousResource(resourceURI),
      let resource = isolated.context.resourceLocation(for: resourceURI),
      resource.identifier.pointer.isRoot,
      resource.identifier.dialect == schema.context.dialect,
      resource.document?.rawSchema == schema.rawSchema
    else { return nil }

    // The independently compiled root already has the exact resource
    // identity the resolver would fetch. Avoid rebuilding that graph.
    isolated.context.cacheSchema(isolated, at: resourceURI.absoluteString)
    var targets: [Int: Schema] = [:]
    var referenceIDs: [URL: Int] = [:]
    var failures: [URL: ValidationIssue] = [:]
    var nodes: [JSONPointer: Int] = [:]

    // Each distinct local URL is bound once. The raw walk discovers every
    // potential reference string before binding (including dormant branches).
    // Sorting makes assignment deterministic without depending on dictionary
    // iteration or the first runtime input.
    for url in references.keys.sorted(by: { $0.absoluteString < $1.absoluteString }) {
      guard let reference = references[url] else { return nil }
      let resolver = ReferenceResolver(
        context: isolated.context,
        referenceURI: reference,
        location: .init(),
        baseURI: resourceURI
      )

      do {
        let target = try resolver.resolveSchema(isDynamic: false)
        let pointer = JSONPointer(from: url.fragment(percentEncoded: false) ?? "")
        guard target.context.sharesStorage(with: isolated.context),
          target.context.dialect == schema.context.dialect,
          target.location == pointer,
          target.rawSchema == schema.rawSchema.value(at: pointer)
        else { return nil }

        let index = nodes[pointer] ?? nodes.count
        nodes[pointer] = index
        if targets[index] == nil { targets[index] = target }
        referenceIDs[url] = index
      } catch let issue as ValidationIssue {
        failures[url] = issue
      } catch let error as ReferenceResolverError {
        failures[url] = .invalidReference(error.description)
      } catch {
        failures[url] = .invalidReference("Unable to resolve schema -- \(error)")
      }
    }

    return PreparedDiagnosticGraph(
      root: isolated,
      targets: targets,
      referenceIDs: referenceIDs,
      failures: failures
    )
  }

  /// A conservative whole-value walk is intentionally independent of keyword
  /// interpretation: references hidden inside unknown data only reduce
  /// admission, never accidentally introduce an unbound runtime reference.
  private static func localPointers(
    _ raw: JSONValue,
    resourceURI: URL
  ) -> [URL: String]? {
    var pending: [(JSONValue, Bool)] = [(raw, true)]
    var references: [URL: String] = [:]
    while let (value, isRoot) = pending.popLast() {
      if let object = value.object {
        guard object["$dynamicRef"] == nil, object["$dynamicAnchor"] == nil,
          isRoot || (object["$id"] == nil && object["$schema"] == nil)
        else { return nil }

        if let rawRef = object["$ref"] {
          guard let reference = rawRef.string, reference.hasPrefix("#"),
            let url = URL(string: reference, relativeTo: resourceURI)?.absoluteURL,
            url.withoutFragment == resourceURI,
            let fragment = url.fragment(percentEncoded: false),
            fragment.isEmpty || fragment.hasPrefix("/")
          else { return nil }
          references[url] = reference
          // Bound preparation work independently of the size of an instance.
          guard references.count <= 128 else { return nil }
        }
        pending.append(contentsOf: object.values.map { ($0, false) })
      } else if let array = value.array {
        pending.append(contentsOf: array.map { ($0, false) })
      }
    }
    return references
  }
}
