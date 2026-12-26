import Foundation

/// A document that schemas are part of, under all of the URLs that lead to it or into it.
final class SchemaDocument: Sendable {
  let rawSchema: JSONValue
  private let compiledSchema = LockIsolated<(any EvaluableSchema)?>(nil)

  init(rawSchema: JSONValue) {
    self.rawSchema = rawSchema
  }

  func value(at pointer: JSONPointer) -> JSONValue? {
    rawSchema.value(at: pointer)
  }

  /// Sets the schema that the whole document was compiled to.
  func setCompiledSchema(_ schema: any EvaluableSchema) {
    compiledSchema.withLock { $0 = schema }
  }

  /// The part of the compiled document at a pointer, if compiling it separately with the given
  /// base URI would yield the same.
  func compiledSchema(at pointer: JSONPointer, baseURI: URL) -> (any EvaluableSchema)? {
    guard let schema = compiledSchema.read({ $0 })?.compiledSchema(at: pointer.path[...]),
      schema.base.uri == baseURI
    else { return nil }
    return schema
  }
}
