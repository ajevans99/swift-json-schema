import Foundation

extension Validator {
  /// Prepares a reusable validator after retrieving explicitly selected documents.
  ///
  /// The caller supplies the retrieval policy. The library never initiates a
  /// network request on its own, discovers additional destinations, or runs
  /// retrieval during validation. Supplied documents take precedence, duplicate
  /// URLs are fetched only once, and retrieval uses bounded structured concurrency.
  ///
  /// References not in the supplied or retrieved documents retain the normal
  /// deferred-resolution behavior. Once preparation completes, validation is
  /// synchronous and does not call the resolver again.
  /// Cancellation is cooperative: the resolver must respect task cancellation
  /// and supply appropriate transport deadlines. Preparation waits for its
  /// structured child tasks to finish; it cannot interrupt a resolver that
  /// ignores cancellation.
  public static func compile(
    _ rawSchema: JSONValue,
    dialect: Dialect = .draft2020_12,
    remoteSchemas: [String: JSONValue] = [:],
    formatValidators: [any FormatValidator] = [],
    baseURI: URL = URL(string: "https://swift-json-schema.invalid/in-memory")!,
    retrieving documentURLs: [URL],
    using retrieve: @Sendable @escaping (URL) async throws -> JSONValue
  ) async throws -> Self {
    try Task.checkCancellation()
    try checkCompilationInputs(rawSchema, formatValidators: formatValidators)
    // Index by the actual fragment-free resource key used by the registry.
    // This preserves distinct serialized URIs instead of relying on URL's
    // equality semantics for keys that are eventually stored as strings.
    var unique: [String: URL] = [:]
    for url in documentURLs {
      let document = url.absoluteURL.withoutFragment ?? url.absoluteURL
      unique[document.absoluteString] = document
    }
    let missing = unique.values.filter { remoteSchemas[$0.absoluteString] == nil }
      .sorted { $0.absoluteString < $1.absoluteString }
    var documents = remoteSchemas
    try await withThrowingTaskGroup(of: (String, JSONValue).self) { group in
      var remaining = missing.makeIterator()
      // Bound simultaneous retrieval without a global actor, lock, or semaphore.
      for _ in 0 ..< min(4, missing.count) {
        guard let url = remaining.next() else { break }
        group.addTask {
          try Task.checkCancellation()
          return (url.absoluteString, try await retrieve(url))
        }
      }
      while let (uri, value) = try await group.next() {
        try Task.checkCancellation()
        documents[uri] = value
        if let url = remaining.next() {
          group.addTask {
            try Task.checkCancellation()
            return (url.absoluteString, try await retrieve(url))
          }
        }
      }
    }
    try Task.checkCancellation()
    return try compile(
      rawSchema,
      dialect: dialect,
      remoteSchemas: documents,
      formatValidators: formatValidators,
      baseURI: baseURI
    )
  }

  /// Parses schema text before performing the same explicit document retrieval
  /// as the JSONValue overload. Malformed JSON does not start retrieval.
  public static func compile(
    schemaText: String,
    dialect: Dialect = .draft2020_12,
    remoteSchemas: [String: JSONValue] = [:],
    formatValidators: [any FormatValidator] = [],
    baseURI: URL = URL(string: "https://swift-json-schema.invalid/in-memory")!,
    retrieving documentURLs: [URL],
    using retrieve: @Sendable @escaping (URL) async throws -> JSONValue
  ) async throws -> Self {
    try Task.checkCancellation()
    return try await compile(
      JSONValue.parse(schemaText),
      dialect: dialect,
      remoteSchemas: remoteSchemas,
      formatValidators: formatValidators,
      baseURI: baseURI,
      retrieving: documentURLs,
      using: retrieve
    )
  }
}
