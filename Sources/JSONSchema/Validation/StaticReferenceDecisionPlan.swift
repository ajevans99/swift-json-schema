import Foundation

/// A frozen, explicitly bounded DAG for the conservative local-reference subset.
/// Node indices are assigned during preparation. The existing decision instructions
/// are reused, and full validation still produces the established diagnostics.
/// Unsupported resources, unresolved targets and cycles decline the optimization.
struct StaticReferenceDecisionPlan: Sendable {
  private let root: DecisionPlan
  private let definitions: [DecisionPlan]

  init?(schema: Schema, baseURI: URL) {
    // Limit the first graph to an unrebased, single HTTP(S) document and
    // direct fragment pointers into its root $defs. No scope/anchor resolution.
    guard baseURI.scheme == "https" || baseURI.scheme == "http",
      baseURI.host != nil, baseURI.fragment == nil, baseURI.query == nil,
      Dialect(uri: baseURI.absoluteString) == nil,
      let values = schema.rawSchema.object?["$defs"]?.object,
      !values.isEmpty, values.count <= 128
    else { return nil }

    let names = values.keys.map(\.rawValue)
    guard names.allSatisfy(Self.isSimpleName) else { return nil }
    let indices = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, $0) })

    func resolve(_ reference: String) -> Int? {
      guard reference.hasPrefix("#/$defs/") else { return nil }
      return indices[String(reference.dropFirst("#/$defs/".count))]
    }

    func prepare(_ schema: Schema, depth: Int, isRoot: Bool = false) -> DecisionPlan? {
      guard depth <= 32 else { return nil }
      if let plan = schema.preparedDecisionPlan { return plan }
      guard let object = schema.schema as? ObjectSchema else { return nil }
      return DecisionPlan(
        schema.rawSchema,
        steps: object.keywordSteps,
        prepareChild: { prepare($0, depth: depth + 1) },
        resolveReference: resolve,
        allowsDefinitions: isRoot
      )
    }

    guard let root = prepare(schema, depth: 0, isRoot: true) else { return nil }
    var rootEdges = Set<Int>()
    root.collectReferences(into: &rootEdges)
    guard !rootEdges.isEmpty else { return nil }

    // Use an isolated transient context for each target, never the reusable
    // diagnostic context. Preparation cannot mutate its lazy reference behavior.
    var definitions: [DecisionPlan] = []
    definitions.reserveCapacity(names.count)
    for name in names {
      guard let value = values[JSONKey(name)],
        let target = try? Schema(
          rawSchema: value,
          context: .init(
            dialect: .draft2020_12,
            remoteSchema: [:],
            formatValidators: [],
            preparesDecisionPlan: true
          ),
          baseURI: baseURI
        ),
        let plan = prepare(target, depth: 0)
      else { return nil }
      definitions.append(plan)
    }

    // Reject every cycle, including through otherwise-unreached branches.
    // The complete evaluator owns recursive and dynamic reference semantics.
    let edges = definitions.map { plan -> Set<Int> in
      var result = Set<Int>()
      plan.collectReferences(into: &result)
      return result
    }
    var visiting = Set<Int>()
    var heights: [Int: Int] = [:]
    func height(_ index: Int) -> Int? {
      if let height = heights[index] { return height }
      guard visiting.insert(index).inserted else { return nil }
      defer { visiting.remove(index) }
      var longest = 0
      for child in edges[index] {
        guard let childHeight = height(child) else { return nil }
        longest = max(longest, childHeight + 1)
        guard longest <= 16 else { return nil }
      }
      heights[index] = longest
      return longest
    }
    for index in definitions.indices where height(index) == nil { return nil }

    self.root = root
    self.definitions = definitions
  }

  func accepts(_ instance: JSONValue) -> Bool {
    root.accepts(instance, definitions: definitions)
  }

  private static func isSimpleName(_ name: String) -> Bool {
    !name.isEmpty
      && name.utf8.allSatisfy {
        (65 ... 90).contains($0) || (97 ... 122).contains($0) || (48 ... 57).contains($0)
          || $0 == 45 || $0 == 46 || $0 == 95
      }
  }
}
