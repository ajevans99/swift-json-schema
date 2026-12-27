import OrderedCollections

/// The keywords of a dialect in the order that they are compiled and evaluated in.
struct KeywordTable: Sendable {
  let types: [any Keyword.Type]
  let names: [JSONKey]
  private let orders: NameTable
  /// What processes the identifier of a schema object.
  let identifierType: any IdentifierKeyword.Type
  /// The keyword whose members are schemas for references.
  let definitions: JSONKey

  // The keywords that affect how a schema object is compiled. Dialects don't have all of them.
  let schema: Int
  let identifier: Int
  let reference: Int
  let minContains: Int
  let maxContains: Int
  let unevaluatedItems: Int
  let unevaluatedProperties: Int

  init(_ types: [any Keyword.Type]) {
    precondition(types.count < UInt64.bitWidth)
    let names = types.map { JSONKey($0.name) }
    let orders = NameTable(names)
    /// If there is no such keyword, this is an order that none has.
    func order(of keyword: any Keyword.Type) -> Int {
      orders.position(of: JSONKey(keyword.name)) ?? types.count
    }
    self.types = types
    self.names = names
    self.orders = orders
    self.identifierType = types.lazy.compactMap { $0 as? any IdentifierKeyword.Type }.first!
    self.definitions = names[types.firstIndex { $0 is any DefinitionsKeyword.Type }!]
    self.schema = order(of: Keywords.SchemaKeyword.self)
    self.identifier = order(of: Keywords.Identifier.self)
    self.reference = order(of: Keywords.Reference.self)
    self.minContains = order(of: Keywords.MinContains.self)
    self.maxContains = order(of: Keywords.MaxContains.self)
    self.unevaluatedItems = order(of: Keywords.UnevaluatedItems.self)
    self.unevaluatedProperties = order(of: Keywords.UnevaluatedProperties.self)
  }

  func order(of name: JSONKey) -> Int? { orders.position(of: name) }

  func appliesInPlace(_ keyword: String) -> Bool {
    order(of: JSONKey(keyword)).map { types[$0].appliesInPlace } ?? false
  }

  /// The keywords to ignore if only some vocabularies are active. The one that decides which are
  /// always applies.
  func inactiveKeywords(vocabularies: Set<String>) -> KeywordOrders {
    var result = KeywordOrders()
    // Without any, there is no restriction.
    if vocabularies.isEmpty { return result }
    for (order, type) in types.enumerated()
    where order != schema && !type.vocabulary.isEmpty && !vocabularies.contains(type.vocabulary) {
      result.insert(order)
    }
    return result
  }
}

/// A set of keywords, which iterates in order.
struct KeywordOrders: Sequence, IteratorProtocol, Sendable {
  private var bits: UInt64 = 0

  mutating func insert(_ order: Int) { bits |= 1 &<< UInt64(order) }

  mutating func subtract(_ other: KeywordOrders) { bits &= ~other.bits }

  mutating func removeAll(except orders: Int...) {
    var kept = KeywordOrders()
    for order in orders where contains(order) { kept.insert(order) }
    self = kept
  }

  func contains(_ order: Int) -> Bool { bits & (1 &<< UInt64(order)) != 0 }

  var count: Int { bits.nonzeroBitCount }

  mutating func next() -> Int? {
    guard bits != 0 else { return nil }
    defer { bits &= bits &- 1 }
    return bits.trailingZeroBitCount
  }
}
