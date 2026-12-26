import JSONSchema
import OrderedCollections

public enum SchemaValue: Sendable, Equatable {
  case boolean(Bool)
  case object(JSONValue.Object)

  public static func == (lhs: SchemaValue, rhs: SchemaValue) -> Bool {
    switch (lhs, rhs) {
    case (.boolean(let l), .boolean(let r)):
      return l == r
    case (.object(let l), .object(let r)):
      // JSON Schema objects are equal regardless of key order; insertion
      // order is preserved purely for deterministic emission. See #149.
      guard l.count == r.count else { return false }
      for (key, value) in l {
        guard r[key] == value else { return false }
      }
      return true
    default:
      return false
    }
  }

  public var object: JSONValue.Object? {
    switch self {
    case .boolean: return nil
    case .object(let dict): return dict
    }
  }

  public var value: JSONValue {
    switch self {
    case .boolean(let bool):
      return .boolean(bool)
    case .object(let dict):
      return .object(dict)
    }
  }

  /// Reads or writes a keyword.
  ///
  /// Writing a keyword to a boolean schema first converts it to its equivalent object schema:
  /// `true` becomes `{}` and `false` becomes `{"not": {}}`, which keeps rejecting every
  /// instance. The `not` keyword is that rejection, so replacing or removing it changes what the
  /// schema accepts. Writing `nil` to a boolean schema leaves it unchanged.
  public subscript(key: JSONKey) -> JSONValue? {
    get {
      switch self {
      case .boolean:
        return nil
      case .object(let dict):
        return dict[key]
      }
    }
    set {
      switch self {
      case .boolean(let allowed):
        guard let newValue else { return }
        var object: JSONValue.Object = allowed ? [:] : ["not": [:]]
        object[key] = newValue
        self = .object(object)
      case .object(var dict):
        // Let go of the object, which would have to be copied otherwise.
        self = .boolean(true)
        // Most schemas have a few keywords.
        if dict.isEmpty { dict.reserveCapacity(4) }
        dict[key] = newValue
        self = .object(dict)
      }
    }
  }

  public subscript(key: String) -> JSONValue? {
    get { self[JSONKey(key)] }
    set { self[JSONKey(key)] = newValue }
  }

  public mutating func merge(_ other: SchemaValue) {
    switch (self, other) {
    case (.boolean, .boolean):
      break
    case (.boolean, .object(let dict)):
      self = .object(dict)
    case (.object(let dict), .boolean):
      self = .object(dict)
    case (.object(var dict1), .object(let dict2)):
      // Let go of the object, which would have to be copied otherwise.
      self = .boolean(true)
      for (key, value2) in dict2 {
        if let value1 = dict1[key] {
          // If both values are objects, merge recursively
          var merged = value1
          merged.merge(value2)
          dict1[key] = merged
        } else {
          dict1[key] = value2
        }
      }
      self = .object(dict1)
    }
  }
}

extension SchemaValue: ExpressibleByDictionaryLiteral {
  public init(dictionaryLiteral elements: (KeywordIdentifier, JSONValue)...) {
    self = .object(JSONValue.Object(stringKeyedPairs: elements))
  }
}

extension SchemaValue: Encodable {
  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .boolean(let bool):
      try container.encode(bool)
    case .object(let dict):
      try container.encode(JSONValue.object(dict))
    }
  }
}
