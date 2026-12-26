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
  nonisolated(unsafe) private var references: [Keywords.Reference] = []
  nonisolated(unsafe) private var isFinished = false
  /// Whether all references that an evaluation can get to have been connected.
  nonisolated(unsafe) private(set) var isComplete = true

  func add(_ reference: Keywords.Reference) {
    guard !isFinished else { return }
    references.append(reference)
  }

  func addDynamicReference() {
    guard !isFinished else { return }
    isComplete = false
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
    guard root.definitionCount <= Self.definitionLimit,
      root.context.identifies(root, in: document)
    else {
      isComplete = false
      return
    }

    // Following one reference can add others.
    var index = 0
    while index < references.count {
      if !references[index].connect(to: root) { isComplete = false }
      index += 1
    }
  }
}
