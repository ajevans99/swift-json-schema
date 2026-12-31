import Foundation

/// A frozen, explicitly bounded DAG for the conservative root-definition
/// subset of local references. The full resolver provides the resource and
/// pointer identities inside an isolated preparation context. Unsupported
/// resources, unresolved targets and cycles decline the optimization.
struct StaticReferenceDecisionPlan: Sendable {
  private let root: DecisionPlan
  private let definitions: [DecisionPlan]
  let diagnostics: PreparedDiagnosticGraph

  init?(schema: Schema, baseURI: URL) {
    guard let rootObject = schema.schema as? ObjectSchema,
      let object = schema.rawSchema.object,
      let resourceURI = rootObject.uri?.withoutFragment,
      resourceURI.scheme == "https" || resourceURI.scheme == "http",
      resourceURI.host != nil, resourceURI.query == nil,
      Dialect(uri: resourceURI.absoluteString) == nil,
      ObjectSchema.canPrepareRootIdentity(
        schemaValue: object,
        location: rootObject.location,
        context: schema.context,
        processedURI: rootObject.uri
      ),
      !schema.context.isAmbiguousResource(resourceURI)
    else { return nil }

    // Only known definition containers at the physical root. A reference
    // via an embedded ID or anchor is not covered by this graph.
    let dialect = schema.context.dialect
    let containers = dialect == .draft7 ? ["definitions", "$defs"] : ["$defs"]
    struct Entry {
      let pointer: JSONPointer
      let value: JSONValue
    }
    var entries: [Entry] = []
    for name in containers {
      if let values = object[name]?.object {
        for (key, value) in values {
          let pointer = JSONPointer().appending(.key(name)).appending(.key(key))
          entries.append(Entry(pointer: pointer, value: value))
        }
      }
    }
    guard !entries.isEmpty, entries.count <= 128 else { return nil }

    // Never seed or mutate the reusable diagnostic context with graph
    // compilation. Create the transient resource registry lazily, only if
    // the actual root instructions encounter a local reference.
    var isolatedRoot: Schema?
    func isolatedResource() -> Schema? {
      if let isolatedRoot { return isolatedRoot }
      guard
        let isolated = try? Schema(
          rawSchema: schema.rawSchema,
          context: .init(
            dialect: dialect,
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
        isolated.context.anchors.isEmpty,
        let resource = isolated.context.resourceLocation(for: resourceURI),
        resource.identifier.pointer.isRoot, resource.identifier.dialect == dialect,
        resource.document?.rawSchema == schema.rawSchema
      else { return nil }
      // The verified resource is already compiled. Seed the isolated
      // resolver's base lookup rather than recompiling the root to bind each
      // local pointer. This is also the retained diagnostic evaluation root.
      isolated.context.cacheSchema(isolated, at: resourceURI.absoluteString)
      isolatedRoot = isolated
      return isolated
    }

    // JSONPointer retains scalar-exact keys. Its numeric segment parsing
    // matches the complete resolver; lookup uses the raw object as well.
    var indices: [JSONPointer: Int] = [:]
    for (index, entry) in entries.enumerated() {
      let canonical = JSONPointer(from: entry.pointer.jsonPointerString)
      guard indices.updateValue(index, forKey: canonical) == nil else { return nil }
    }
    var resolvedURLs: [URL: Int] = [:]
    var targets: [Int: Schema] = [:]
    func resolve(_ reference: String) -> Int? {
      guard let url = URL(string: reference, relativeTo: resourceURI)?.absoluteURL,
        url.withoutFragment == resourceURI,
        let fragment = url.fragment(percentEncoded: false), fragment.hasPrefix("/"),
        let index = indices[JSONPointer(from: fragment)],
        resolvedURLs[url].map({ $0 == index }) ?? true
      else { return nil }
      if targets[index] == nil {
        guard let isolated = isolatedResource() else { return nil }
        let resolver = ReferenceResolver(
          context: isolated.context,
          referenceURI: reference,
          location: .init(),
          baseURI: resourceURI
        )
        guard let target = try? resolver.resolveSchema(isDynamic: false),
          target.context.sharesStorage(with: isolated.context),
          target.context.dialect == dialect,
          target.location == JSONPointer(from: entries[index].pointer.jsonPointerString),
          target.rawSchema == entries[index].value,
          target.rawSchema.object?["$id"] == nil
        else { return nil }
        targets[index] = target
      }
      resolvedURLs[url] = index
      return index
    }

    func prepare(_ schema: Schema, depth: Int, isRoot: Bool = false) -> DecisionPlan? {
      guard depth <= 32, schema.context.dialect == dialect else { return nil }
      if let plan = schema.preparedDecisionPlan { return plan }
      guard let object = schema.schema as? ObjectSchema else { return nil }
      // Child references must have the same base as the root. A sibling
      // resource, unknown dialect or fragment anchor cannot enter this DAG.
      guard object.uri?.withoutFragment == resourceURI else { return nil }
      return DecisionPlan(
        schema.rawSchema,
        steps: object.keywordSteps,
        prepareChild: { prepare($0, depth: depth + 1) },
        resolveReference: resolve,
        allowsDefinitions: isRoot,
        dialect: dialect,
        allowsRootIdentity: isRoot,
        allowsInertFormat: true
      )
    }
    guard let root = prepare(schema, depth: 0, isRoot: true) else { return nil }
    var rootEdges = Set<Int>()
    root.collectReferences(into: &rootEdges)
    guard !rootEdges.isEmpty else { return nil }

    // Keep node indices stable, preparing the reachable graph only. Unused
    // definitions do not run during validation. Every reachable branch must
    // be decidable: no short-circuit may suppress an operational error.
    var definitions = Array(repeating: DecisionPlan.boolean(false), count: entries.count)
    var visiting = Set<Int>()
    var heights: [Int: Int] = [:]
    func prepareDefinition(_ index: Int) -> Int? {
      if let height = heights[index] { return height }
      guard visiting.insert(index).inserted,
        visiting.count <= 17,
        let target = targets[index],
        let plan = prepare(target, depth: 0)
      else { return nil }
      defer { visiting.remove(index) }
      var edges = Set<Int>()
      plan.collectReferences(into: &edges)
      var longest = 0
      for child in edges {
        guard let height = prepareDefinition(child) else { return nil }
        longest = max(longest, height + 1)
        guard longest <= 16 else { return nil }
      }
      definitions[index] = plan
      heights[index] = longest
      return longest
    }
    for index in rootEdges where prepareDefinition(index) == nil { return nil }

    guard
      let isolatedRoot,
      let diagnostics = PreparedDiagnosticGraph(
        root: isolatedRoot,
        targets: targets,
        referenceIDs: resolvedURLs
      )
    else { return nil }
    self.root = root
    self.definitions = definitions
    self.diagnostics = diagnostics
  }

  func accepts(_ instance: JSONValue) -> Bool {
    root.accepts(instance, definitions: definitions)
  }
}
