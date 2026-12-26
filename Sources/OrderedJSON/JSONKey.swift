import Foundation
import OrderedCollections

/// A decoded JSON member name with Unicode-scalar-exact equality and hashing.
///
/// Unlike Swift String, canonically equivalent spellings remain distinct.
public struct JSONKey: RawRepresentable, Hashable, Sendable, ExpressibleByStringLiteral,
  CustomStringConvertible, Comparable, Codable
{
  public let rawValue: String

  public init(_ value: String) { rawValue = value }

  public init(rawValue: String) { self.init(rawValue) }

  public init(stringLiteral value: String) { self.init(value) }

  public var description: String { rawValue }

  // Equal UTF-8 bytes means equal Unicode scalars. Both operations work on the bytes directly:
  // they skip String's canonical-equivalence work, so non-ASCII keys are faster than String keys.
  public static func == (lhs: Self, rhs: Self) -> Bool {
    // Short strings with the same characters usually have the same representation, and long ones
    // often share their storage.
    if lhs.hasSameRepresentation(as: rhs) { return true }
    guard lhs.rawValue.utf8.count == rhs.rawValue.utf8.count else { return false }
    let fast = lhs.rawValue.utf8.withContiguousStorageIfAvailable { l in
      rhs.rawValue.utf8.withContiguousStorageIfAvailable { r in
        l.isEmpty || l.baseAddress == r.baseAddress
          || memcmp(l.baseAddress!, r.baseAddress!, l.count) == 0
      }
    }
    if let fast, let fast { return fast }
    return lhs.rawValue.utf8.elementsEqual(rhs.rawValue.utf8)
  }

  /// Whether two names are certain to be equal without looking at their characters.
  @inlinable
  package func hasSameRepresentation(as other: Self) -> Bool {
    withUnsafeBytes(of: rawValue) { lhs in
      withUnsafeBytes(of: other.rawValue) { rhs in
        memcmp(lhs.baseAddress!, rhs.baseAddress!, MemoryLayout<String>.size) == 0
      }
    }
  }

  public func hash(into hasher: inout Hasher) {
    let hashed: Void? = rawValue.utf8.withContiguousStorageIfAvailable {
      hasher.combine(bytes: UnsafeRawBufferPointer($0))
    }
    if hashed == nil {
      var spelling = rawValue
      spelling.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
    }
  }

  public static func < (lhs: Self, rhs: Self) -> Bool {
    // UTF-8 has the same order as Unicode scalars.
    lhs.rawValue.utf8.lexicographicallyPrecedes(rhs.rawValue.utf8)
  }

  public init(from decoder: any Decoder) throws {
    self.init(try decoder.singleValueContainer().decode(String.self))
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }
}

public enum JSONKeyConversionError: Error, Equatable, Sendable {
  case canonicalCollision(first: JSONKey, second: JSONKey)
}

extension OrderedDictionary where Key == JSONKey {
  /// Imports the names still present in a Swift dictionary; previously lost names cannot be recovered.
  public init(stringKeyed dictionary: [String: Value]) {
    self.init(stringKeyedPairs: dictionary.map { ($0.key, $0.value) })
  }

  public init(stringKeyed dictionary: OrderedDictionary<String, Value>) {
    self.init(stringKeyedPairs: dictionary.map { ($0.key, $0.value) })
  }

  /// Exact duplicate names take the last value and position. No normalization is performed.
  public init<S: Sequence>(stringKeyedPairs pairs: S) where S.Element == (String, Value) {
    self.init()
    for (name, value) in pairs {
      let key = JSONKey(name)
      removeValue(forKey: key)
      self[key] = value
    }
  }

  public subscript(_ name: String) -> Value? {
    get { self[JSONKey(name)] }
    set { self[JSONKey(name)] = newValue }
  }

  @discardableResult
  public mutating func removeValue(forKey name: String) -> Value? {
    removeValue(forKey: JSONKey(name))
  }

  /// Exports without silently collapsing canonically equivalent, scalar-distinct names.
  public func stringKeyed() throws(JSONKeyConversionError) -> OrderedDictionary<String, Value> {
    var result = OrderedDictionary<String, Value>()
    result.reserveCapacity(count)
    for (key, value) in self {
      if let index = result.index(forKey: key.rawValue) {
        throw .canonicalCollision(first: JSONKey(result.keys[index]), second: key)
      }
      result[key.rawValue] = value
    }
    return result
  }

  public func stringKeyedDictionary() throws(JSONKeyConversionError) -> [String: Value] {
    Dictionary(uniqueKeysWithValues: try stringKeyed().map { ($0.key, $0.value) })
  }

  /// The first pair of names that would merge as Swift String keys, if any.
  ///
  /// Two different all-ASCII names are never canonically equivalent, so objects whose names are
  /// all ASCII are checked without allocating. One non-ASCII name is enough to need the full
  /// check: `"\u{212A}"` (KELVIN SIGN) equals `"K"` as a String.
  func canonicalCollision() -> JSONKeyConversionError? {
    guard keys.contains(where: { !$0.isASCII }) else { return nil }
    do {
      _ = try stringKeyed()
      return nil
    } catch {
      return error
    }
  }
}

extension JSONKey {
  fileprivate var isASCII: Bool {
    rawValue.utf8.withContiguousStorageIfAvailable { $0.allSatisfy { $0 < 0x80 } }
      ?? rawValue.utf8.allSatisfy { $0 < 0x80 }
  }
}

extension Dictionary where Key == JSONKey {
  public subscript(_ name: String) -> Value? {
    get { self[JSONKey(name)] }
    set { self[JSONKey(name)] = newValue }
  }
}
