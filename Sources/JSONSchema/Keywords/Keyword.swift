import Foundation

public typealias KeywordIdentifier = String

package protocol Keyword: Sendable {
  /// The name of the keyword, such as `type` or `minLength`.
  static var name: KeywordIdentifier { get }

  /// The vocabulary URI that defines this keyword.
  static var vocabulary: String { get }

  var value: JSONValue { get }
  var context: KeywordContext { get }

  init(value: JSONValue, context: KeywordContext)
}

package struct KeywordContext {
  let location: JSONPointer
  let context: Context
  let uri: URL
  /// Shared by the keywords of one schema object, which also share `uri`.
  private let locations: SchemaCache?

  package init(
    location: JSONPointer = .init(),
    context: Context = .init(dialect: .draft2020_12),
    uri: URL = .init(fileURLWithPath: #file)
  ) {
    self.init(location: location, context: context, uri: uri, locations: nil)
  }

  init(location: JSONPointer, context: Context, uri: URL, locations: SchemaCache?) {
    self.location = location
    self.context = context
    self.uri = uri
    self.locations = locations
  }
}

extension KeywordContext {
  func absoluteKeywordLocation() -> URL? {
    guard let locations, case .key(let name)? = location.path.last else {
      return computeAbsoluteKeywordLocation(for: location)
    }
    if let prepared = locations.frozenKeywordLocation(named: name.rawValue) { return prepared }
    if context.isFrozenDiagnosticEvaluation { return computeAbsoluteKeywordLocation(for: location) }
    return locations.keywordLocation(named: name.rawValue) {
      computeAbsoluteKeywordLocation(for: location)
    }
  }

  /// The absolute location of another keyword in the same schema object.
  func absoluteSiblingKeywordLocation(named name: String) -> URL? {
    guard let locations else {
      return computeAbsoluteKeywordLocation(for: siblingLocation(named: name))
    }
    if let prepared = locations.frozenKeywordLocation(named: name) { return prepared }
    if context.isFrozenDiagnosticEvaluation {
      return computeAbsoluteKeywordLocation(for: siblingLocation(named: name))
    }
    return locations.keywordLocation(named: name) {
      computeAbsoluteKeywordLocation(for: siblingLocation(named: name))
    }
  }

  func siblingLocation(named name: String) -> JSONPointer {
    location.dropLast().appending(.key(name))
  }

  private func computeAbsoluteKeywordLocation(for pointer: JSONPointer) -> URL? {
    context.absoluteLocation(for: pointer, relativeTo: uri)
  }
}

extension Context {
  /// Absolute diagnostic and annotation URIs identify the location within the
  /// resource, while keywordLocation retains the physical document pointer.
  func absoluteLocation(for pointer: JSONPointer, relativeTo baseURI: URL) -> URL? {
    if let frozenDiagnosticCatalog {
      return frozenDiagnosticCatalog.absoluteLocation(for: pointer, relativeTo: baseURI)
    }
    let resource = baseURI.withoutFragment ?? baseURI
    let resourceRoot = pointer.isRoot ? .init() : identifierRegistry[resource]?.pointer ?? .init()
    return pointer.relative(toBase: resourceRoot).absoluteLocation(relativeTo: resource)
  }
}
