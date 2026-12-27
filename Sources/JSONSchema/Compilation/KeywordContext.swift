import Foundation

/// What the keywords of one schema object have in common.
///
/// Keywords and the schemas inside them refer to it, so it must never refer to them.
package final class KeywordContext: Sendable {
  let context: Context
  let position: SchemaPosition
  /// The resource that the schema object belongs to.
  let resource: SchemaResource
  /// The keywords that schemas inside it ignore, if they are limited to some vocabularies.
  let inactiveKeywords: KeywordOrders?
  /// Whether it is certain that no schema inside it declares an identifier or an anchor.
  let isFreeOfIdentifiers: Bool
  /// Connects references inside the document, if it is compiled as a whole.
  let linker: ReferenceLinker?
  /// What may keep evaluations of the schema object from having an outcome. Only changes while it
  /// is being compiled, before other threads can see it.
  nonisolated(unsafe) private(set) var risks: EvaluationRisks = []

  /// A keyword as errors or annotations describe it. Both have the pointer from the root of the
  /// document, but the URLs differ if the schema belongs to a resource inside it.
  ///
  /// An object, because copying a URL takes many times as long as retaining one.
  final class Location: Sendable {
    let pointer: JSONPointer
    let url: URL?
    /// The strings of both, which output formats consist of.
    let pointerString: String
    let urlString: String?

    init(pointer: JSONPointer, url: URL?) {
      self.pointer = pointer
      self.url = url
      self.pointerString = pointer.jsonPointerString
      self.urlString = url?.absoluteString
    }
  }

  // Building URLs would dominate validation if it was repeated for every instance. Both are only
  // accessed through `resource.synchronized`.
  nonisolated(unsafe) private var errorLocations = NumberTable<Location>()
  nonisolated(unsafe) private var annotationLocations = NumberTable<Location>()

  var uri: URL { resource.uri }

  init(
    context: Context,
    position: SchemaPosition,
    resource: SchemaResource,
    inactiveKeywords: KeywordOrders? = nil,
    isFreeOfIdentifiers: Bool = false,
    linker: ReferenceLinker? = nil
  ) {
    self.context = context
    self.position = position
    self.resource = resource
    self.inactiveKeywords = inactiveKeywords
    self.isFreeOfIdentifiers = isFreeOfIdentifiers
    self.linker = linker
  }

  // MARK: - Locations

  func pointer(to keyword: String) -> JSONPointer {
    position.pointer.appending(.key(keyword))
  }

  /// Where errors say that a keyword of the schema object is.
  func errorLocation(of keyword: AnyObject, named name: String) -> Location {
    let identifier = ObjectIdentifier(keyword)
    if let known = resource.synchronized({ errorLocations[identifier] }) { return known }

    let pointer = pointer(to: name)
    let location = Location(pointer: pointer, url: resource.location(of: pointer))
    resource.synchronized { errorLocations.set(location, for: identifier) }
    return location
  }

  /// Where annotations say that a keyword of the schema object is.
  func annotationLocation(of keyword: AnyObject, named name: String) -> Location {
    let identifier = ObjectIdentifier(keyword)
    if let known = resource.synchronized({ annotationLocations[identifier] }) { return known }

    let pointer = pointer(to: name)
    let root = context.identifierRegistry[resource.url]?.pointer ?? .init()
    let url = resource.location(of: pointer.relative(toBase: root))
    let location = Location(pointer: pointer, url: url)
    resource.synchronized { annotationLocations.set(location, for: identifier) }
    return location
  }

  /// The names that `properties` has schemas for, once it has been compiled.
  nonisolated(unsafe) var propertyNames: NameTable?

  func add(_ risks: EvaluationRisks) { self.risks.formUnion(risks) }

  // MARK: - Subschemas

  /// Compiles a schema in the value of a keyword that applies it.
  func compile(
    _ rawSchema: JSONValue,
    in keyword: String,
    at member: JSONPointer.Component? = nil
  ) throws(SchemaIssue) -> CompiledSchema {
    let schema = try compileSeparately(rawSchema, in: keyword, at: member)
    add(schema.risks)
    return schema
  }

  /// Compiles a schema in the value of a keyword that doesn't apply it.
  func compileSeparately(
    _ rawSchema: JSONValue,
    in keyword: String,
    at member: JSONPointer.Component? = nil,
    isFreeOfIdentifiers: Bool = false
  ) throws(SchemaIssue) -> CompiledSchema {
    try CompiledSchema(
      rawSchema,
      at: .inside(self, keyword: keyword, member: member),
      in: resource,
      context: context,
      inactiveKeywords: inactiveKeywords,
      isFreeOfIdentifiers: self.isFreeOfIdentifiers || isFreeOfIdentifiers,
      linker: linker
    )
  }

  /// Compiles the value of a keyword. An invalid schema accepts everything.
  func compileValue(_ rawSchema: JSONValue, of keyword: String) -> CompiledSchema {
    if let schema = try? compile(rawSchema, in: keyword) { return schema }
    return CompiledSchema(
      accepting: true,
      at: .inside(self, keyword: keyword),
      in: resource,
      context: context
    )
  }

  /// Compiles the elements of the value of a keyword, except for invalid schemas.
  func compileElements(_ value: JSONValue, of keyword: String) -> [CompiledSchema] {
    guard case .array(let elements) = value else { return [] }
    var schemas: [CompiledSchema] = []
    schemas.reserveCapacity(elements.count)
    for (index, element) in elements.enumerated() {
      if let schema = try? compile(element, in: keyword, at: .index(index)) {
        schemas.append(schema)
      }
    }
    return schemas
  }

  /// Compiles the members of the value of a keyword, except for invalid schemas.
  func compileMembers(
    _ value: JSONValue,
    of keyword: String
  ) -> (names: ContiguousArray<JSONKey>, schemas: [CompiledSchema]) {
    guard case .object(let members) = value else { return ([], []) }
    var names: ContiguousArray<JSONKey> = []
    var schemas: [CompiledSchema] = []
    names.reserveCapacity(members.count)
    schemas.reserveCapacity(members.count)
    for (name, member) in members {
      if let schema = try? compile(member, in: keyword, at: .key(name)) {
        names.append(name)
        schemas.append(schema)
      }
    }
    return (names, schemas)
  }
}
