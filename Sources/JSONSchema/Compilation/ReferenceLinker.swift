/// Connects references with their targets while a document is compiled.
///
/// Evaluations can follow connected references without asking anyone. Only a pointer into the same
/// document can be connected. Others are resolved when an evaluation gets to them, because their
/// targets may depend on the evaluation or not even exist yet.
final class ReferenceLinker: Sendable {
  /// How many definitions a document may have to be connected as a whole, which compiles all that
  /// references lead to. Instances are unlikely to use every part of a larger one.
  private static let definitionLimit = 32

  // No other thread can see the document before its references are connected. After that, none of
  // this changes anymore.
  nonisolated(unsafe) private var references: [any ReferenceKeyword] = []
  nonisolated(unsafe) private var isFinished = false
  /// Whether all references that an evaluation can get to have been connected.
  nonisolated(unsafe) private(set) var isComplete = true
  /// Whether references inside the document that are only a fragment lead into it.
  nonisolated(unsafe) private(set) var isIdentified = false
  /// The risks that references turned out not to have.
  nonisolated(unsafe) private(set) var excludedRisks: EvaluationRisks = []

  func add(_ reference: any ReferenceKeyword) {
    guard !isFinished else { return }
    references.append(reference)
  }

  /// Connects references inside a compiled document, including the ones in definitions that are
  /// only compiled because of that.
  func finish(_ document: SchemaDocument, compiledAs root: CompiledSchema) {
    // The references refer to the linker, so it must not keep them.
    defer {
      isFinished = true
      references = []
    }
    guard !references.isEmpty else { return }
    isIdentified = root.context.identifies(root, in: document)
    guard root.definitionCount <= Self.definitionLimit, isIdentified else {
      isComplete = false
      return
    }

    // Following one reference can add others.
    var index = 0
    while index < references.count {
      if !references[index].connect(to: root) { isComplete = false }
      index += 1
    }

    // Looking for loops isn't worth it in documents with very many references.
    if isComplete, references.count <= 256, !hasRiskyTarget, !hasLoop {
      excludedRisks = .references
    }
  }

  private var hasRiskyTarget: Bool {
    references.contains {
      $0.connectedTarget?._withUnsafeGuaranteedRef { $0.risks.contains(.keywords) } ?? true
    }
  }

  /// Whether a reference leads back to itself without moving into the instance.
  private var hasLoop: Bool {
    // The references that applying the schema with some keywords to an instance follows for it.
    var followedReferences: [ObjectIdentifier: [Int]] = [:]
    for (index, reference) in references.enumerated() {
      var context = reference.context
      while true {
        followedReferences[ObjectIdentifier(context), default: []].append(index)
        guard case .inside(let parent, let keyword, _) = context.position,
          context.context.dialect.keywordTable.appliesInPlace(keyword)
        else { break }
        context = parent
      }
    }

    var isVisited = Array(repeating: false, count: references.count)
    var isOnPath = isVisited
    func leadsToLoop(_ index: Int) -> Bool {
      if isOnPath[index] { return true }
      if isVisited[index] { return false }
      isVisited[index] = true
      isOnPath[index] = true
      defer { isOnPath[index] = false }
      guard let target = references[index].connectedTarget?.takeUnretainedValue(),
        let context = target.keywords.first?.context
      else { return false }
      return followedReferences[ObjectIdentifier(context), default: []].contains(where: leadsToLoop)
    }
    return references.indices.contains(where: leadsToLoop)
  }
}
