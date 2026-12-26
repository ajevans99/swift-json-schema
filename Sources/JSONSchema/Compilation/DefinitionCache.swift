import OrderedJSON

/// Remembers the definitions that values were parsed with.
///
/// Types build their components again whenever someone asks for their schema, so parsing would
/// otherwise compile the same definition for each value, which takes longer than parsing most of
/// them.
package enum DefinitionCache {
  /// How many definitions to keep. Few programs parse values of more types over and over.
  private static let capacity = 64
  private static let schemas = LockIsolated<[UInt64: Schema]>([:])

  /// The schema with a definition, in a context without remote schemas or format validators.
  package static func schema(definedBy definition: JSONValue) -> Schema {
    let hash = definition.quickHash
    if let known = schemas.read({ $0[hash] }), known.rawSchema.isIdentical(to: definition) {
      return known
    }

    let schema = Schema(definedBy: definition, context: Context(dialect: .draft2020_12))
    schemas.withLock { schemas in
      if schemas.count >= capacity { schemas.removeAll() }
      schemas[hash] = schema
    }
    return schema
  }
}

extension Schema {
  /// Creates a schema that rejects everything if its definition is invalid.
  package init(definedBy definition: JSONValue, context: Context) {
    do {
      self = try Schema(rawSchema: definition, location: .init(), context: context)
    } catch {
      // If schema construction fails (e.g., vocabulary issues), fall back to a false schema.
      // This conservative default maintains previous behavior.
      self = Schema(accepting: false, context: context)
    }
  }
}
