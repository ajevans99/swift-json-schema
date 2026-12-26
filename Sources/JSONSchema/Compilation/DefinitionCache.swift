import OrderedJSON

/// Remembers the definitions that values were parsed with.
///
/// Types build their components again whenever someone asks for their schema, so parsing would
/// otherwise compile the same definition for each value, which takes longer than parsing most of
/// them.
package enum DefinitionCache {
  private struct Entry: Sendable {
    let schema: Schema
    /// How much references could find before the first evaluation.
    private let declarationCount: Int

    init(definition: JSONValue) {
      schema = Schema(definedBy: definition)
      declarationCount = schema.context.declarationCount
    }

    /// Whether the schema is still like a new one. An evaluation can compile a part of it that
    /// nothing else knew about. If that declares an identifier or an anchor, references may lead
    /// elsewhere from then on.
    var isLikeNew: Bool {
      !schema.dependsOnDynamicScope || schema.context.declarationCount == declarationCount
    }
  }

  /// How many definitions to keep. Few programs parse values of more types over and over.
  private static let capacity = 64
  private static let entries = LockIsolated<[UInt64: Entry]>([:])

  /// Evaluates an instance with a definition, in a context without remote schemas or format
  /// validators. Other evaluations with the same definition make no difference.
  package static func evaluate(
    _ instance: JSONValue,
    with definition: JSONValue
  ) -> SchemaEvaluation {
    let entry = entry(for: definition)
    if entry.isLikeNew {
      let evaluation = entry.schema.evaluate(instance)
      if entry.isLikeNew { return evaluation }
    }
    return Schema(definedBy: definition).evaluate(instance)
  }

  private static func entry(for definition: JSONValue) -> Entry {
    let hash = definition.quickHash
    if let known = entries.read({ $0[hash] }), known.schema.rawSchema.isIdentical(to: definition) {
      return known
    }

    let entry = Entry(definition: definition)
    entries.withLock { entries in
      if entries.count >= capacity { entries.removeAll() }
      entries[hash] = entry
    }
    return entry
  }
}

extension Schema {
  /// Creates a schema that rejects everything if its definition is invalid.
  package init(
    definedBy definition: JSONValue,
    context: Context = Context(dialect: .draft2020_12)
  ) {
    do {
      self = try Schema(rawSchema: definition, location: .init(), context: context)
    } catch {
      // If schema construction fails (e.g., vocabulary issues), fall back to a false schema.
      // This conservative default maintains previous behavior.
      self = Schema(accepting: false, context: context)
    }
  }
}
