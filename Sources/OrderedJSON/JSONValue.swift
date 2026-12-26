import Foundation
import OrderedCollections

/// A JSON value.
///
/// This type represents a JSON value, which can be a string, number, object, array, boolean, or null.
///
/// You can create a `Value` instance using the enum cases, or by using the provided
/// `ExpressibleBy*Literal` conformances.
/// ```swift
///     let value: Value = "Hello, world!"
///     let value: Value = 42
///     let value: Value = 42.0
///     let value: Value = ["key": "value"]
///     let value: Value = ["Hello", "world"]
///     let value: Value = true
///     let value: Value = false
///     let value: Value = nil
/// ```
///
/// Object values are stored in an ``OrderedCollections/OrderedDictionary`` so
/// that the insertion order of keys is preserved by encoding, equality (which
/// is order-insensitive) is unchanged, and downstream consumers get
/// reproducible JSON output. See issue #149 for the rationale.
///
/// - SeeAlso: ``JSONType``
public enum JSONValue: Hashable, Equatable, Sendable {
  /// Insertion-ordered members with decoded Unicode-scalar-exact names.
  ///
  /// Export with `stringKeyed()` or `stringKeyedDictionary()` to reject Swift String
  /// collisions explicitly. Generic keyed Codable encoding rejects them as well.
  public typealias Object = OrderedDictionary<JSONKey, JSONValue>
  case string(String)
  case numberLiteral(JSONNumberLiteral)
  case object(Object)
  case array([Self])
  case boolean(Bool)
  case null

  private static func hashUTF8(of string: String, into hasher: inout Hasher) {
    var string = string
    string.withUTF8 { utf8 in
      hasher.combine(utf8.count)
      hasher.combine(bytes: UnsafeRawBufferPointer(utf8))
    }
  }

  public var primitive: JSONType {
    switch self {
    case .string: return .string
    case .numberLiteral(let number): return number.isInteger ? .integer : .number
    case .object: return .object
    case .array: return .array
    case .boolean: return .boolean
    case .null: return .null
    }
  }

  public func hash(into hasher: inout Hasher) {
    switch self {
    case .string(let value):
      hasher.combine(0)
      // String equality (below) compares unicode scalars verbatim — *not*
      // Swift's canonical String equality — so the hash must use the same
      // representation. UTF-8 is a one-to-one encoding of the scalar sequence, so hashing
      // its bytes preserves the contract `lhs == rhs` ⇒ `lhs.hashValue == rhs.hashValue`.
      JSONValue.hashUTF8(of: value, into: &hasher)
    case .numberLiteral(let value):
      hasher.combine(1)
      hasher.combine(value)
    case .object(let dictionary):
      hasher.combine(2)
      // JSON objects are unordered for equality, so hash order-insensitively
      // via XOR of per-pair hashes.
      var combined: Int = 0
      for (key, value) in dictionary {
        var pairHasher = Hasher()
        pairHasher.combine(key)
        pairHasher.combine(value)
        combined ^= pairHasher.finalize()
      }
      hasher.combine(combined)
    case .array(let array):
      hasher.combine(3)
      hasher.combine(array)
    case .boolean(let value):
      hasher.combine(4)
      hasher.combine(value)
    case .null:
      hasher.combine(5)
    }
  }

  public static func == (lhs: JSONValue, rhs: JSONValue) -> Bool {
    // Matching both at once would copy them, which takes longer than comparing most values.
    switch lhs {
    case .string(let value):
      // Swift uses canonical equality for strings, but JSON string equality is based on Unicode scalar equality.
      // For example, "ä" (U+00E4) and "ä" (U+0061 U+0308) are canonically equal in Swift, but not in JSON.
      // See `const.json` test cases in JSON Schema Test Suite for more details.
      // Member names have the same kind of equality.
      guard case .string(let other) = rhs else { return false }
      return JSONKey(value) == JSONKey(other)
    case .numberLiteral(let number):
      guard case .numberLiteral(let other) = rhs else { return false }
      return number == other
    case .object(let members):
      guard case .object(let others) = rhs else { return false }
      return members.hasSameMembers(as: others)
    case .array(let elements):
      guard case .array(let others) = rhs else { return false }
      return elements == others
    case .boolean(let value):
      guard case .boolean(let other) = rhs else { return false }
      return value == other
    case .null:
      guard case .null = rhs else { return false }
      return true
    }
  }
}

extension JSONValue {
  /// Whether two values are written the same way, including the order of members and the spelling
  /// of numbers.
  package func isIdentical(to other: JSONValue) -> Bool {
    switch self {
    case .numberLiteral(let number):
      guard case .numberLiteral(let other) = other else { return false }
      return number.isSpelled(like: other)
    case .object(let members):
      guard case .object(let others) = other else { return false }
      return members.isIdentical(to: others)
    case .array(let elements):
      guard case .array(let others) = other, elements.count == others.count else { return false }
      return elements.indices.allSatisfy { elements[$0].isIdentical(to: others[$0]) }
    case .string, .boolean, .null:
      return self == other
    }
  }

  /// Whether both are objects and copies of each other, so that they are certain to be equal.
  package func isCopy(of other: JSONValue) -> Bool {
    guard case .object(let members) = self, case .object(let others) = other else { return false }
    return members.count == others.count && members.sharesStorage(with: others)
  }
}

extension JSONValue.Object {
  /// Whether both have equal members. JSON objects are unordered, even though we store members in
  /// an OrderedDictionary for deterministic emission. See issue #149.
  fileprivate func hasSameMembers(as other: Self) -> Bool {
    guard count == other.count else { return false }
    if sharesStorage(with: other) { return true }
    return (0 ..< count)
      .allSatisfy { index in
        // Equal objects usually have their members in the same order.
        if keys[index] == other.keys[index] { return values[index] == other.values[index] }
        guard let position = other.index(forKey: keys[index]) else { return false }
        return values[index] == other.values[position]
      }
  }

  fileprivate func isIdentical(to other: Self) -> Bool {
    guard count == other.count else { return false }
    return sharesStorage(with: other)
      || (0 ..< count)
        .allSatisfy {
          keys[$0] == other.keys[$0] && values[$0].isIdentical(to: other.values[$0])
        }
  }

  /// Whether both are copies of the same object, so that they are certain to be equal.
  fileprivate func sharesStorage(with other: Self) -> Bool {
    values.withUnsafeBufferPointer { values in
      other.values.withUnsafeBufferPointer { $0.baseAddress == values.baseAddress }
    }
      && keys.withContiguousStorageIfAvailable { keys in
        other.keys.withContiguousStorageIfAvailable { $0.baseAddress == keys.baseAddress }
      } == .some(true)
  }
}

extension JSONValue {
  /// Constructs a JSON integer without losing precision.
  public static func integer(_ value: Int) -> Self {
    .numberLiteral(JSONNumberLiteral(value))
  }

  /// Constructs a number from a finite Swift double's decimal representation.
  ///
  /// - Precondition: `value` is finite. For untrusted values, use the throwing
  ///   ``JSONNumberLiteral/init(_:)-(Double)`` initializer instead.
  public static func number(_ value: Double) -> Self {
    do {
      return .numberLiteral(try JSONNumberLiteral(value))
    } catch {
      preconditionFailure("Cannot construct a JSON number: \(error)")
    }
  }

  public var string: String? {
    if case .string(let value) = self { return value }
    return nil
  }

  /// The original, validated JSON number token.
  public var numberLiteral: JSONNumberLiteral? {
    if case .numberLiteral(let value) = self { return value }
    return nil
  }

  /// A finite double approximation, or `nil` for nonnumbers or range failures.
  /// Use ``JSONNumberLiteral/doubleValue()`` to receive conversion errors.
  public var number: Double? {
    try? numberLiteral?.doubleValue()
  }

  /// An exact Swift integer, regardless of the number's original spelling.
  public var integer: Int? {
    try? numberLiteral?.integerValue()
  }

  public var object: Object? {
    if case .object(let value) = self { return value }
    return nil
  }

  public var array: [JSONValue]? {
    if case .array(let value) = self { return value }
    return nil
  }

  public var boolean: Bool? {
    if case .boolean(let value) = self { return value }
    return nil
  }

  public var isNull: Bool {
    if case .null = self { return true }
    return false
  }
}

extension JSONValue {
  public var numeric: Double? {
    number
  }
}

extension JSONValue: CustomStringConvertible {
  public var description: String {
    switch self {
    case .string(let value):
      return "\"\(value)\""
    case .numberLiteral(let value):
      return value.rawValue
    case .object(let value):
      let pairs = value.map { "\"\($0.key)\": \($0.value.description)" }
      return "{\(pairs.joined(separator: ", "))}"
    case .array(let value):
      return "[\(value.map { $0.description }.joined(separator: ", "))]"
    case .boolean(let value):
      return value ? "true" : "false"
    case .null:
      return "null"
    }
  }
}
