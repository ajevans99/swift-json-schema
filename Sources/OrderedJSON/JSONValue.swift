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
    switch lhs {
    case .string(let value):
      guard case .string(let other) = rhs else { return false }
      // JSON equality uses exact Unicode scalars, not Swift canonical equivalence.
      return JSONKey(value) == JSONKey(other)
    case .numberLiteral(let value):
      guard case .numberLiteral(let other) = rhs else { return false }
      return value == other
    case .object(let members):
      guard case .object(let others) = rhs, members.count == others.count else {
        return false
      }
      // Equal objects commonly have the same insertion order. Avoid hash
      // lookups in that case, but preserve order-independent JSON equality.
      for (index, member) in members.enumerated() {
        if member.key == others.keys[index] {
          guard member.value == others.values[index] else { return false }
        } else {
          guard others[member.key] == member.value else { return false }
        }
      }
      return true
    case .array(let values):
      guard case .array(let others) = rhs else { return false }
      return values == others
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
    var result = ""
    appendDescription(to: &result)
    return result
  }

  /// Builds the existing human-readable description without allocating an
  /// array of strings for every object and array. This is not serialization:
  /// escaping and compact JSON remain the responsibility of serialized().
  private func appendDescription(to result: inout String) {
    switch self {
    case .string(let value):
      result.append("\"")
      result.append(value)
      result.append("\"")
    case .numberLiteral(let value):
      result.append(value.rawValue)
    case .object(let members):
      result.append("{")
      for (index, member) in members.enumerated() {
        if index != 0 { result.append(", ") }
        result.append("\"")
        result.append(member.key.rawValue)
        result.append("\": ")
        member.value.appendDescription(to: &result)
      }
      result.append("}")
    case .array(let values):
      result.append("[")
      for (index, value) in values.enumerated() {
        if index != 0 { result.append(", ") }
        value.appendDescription(to: &result)
      }
      result.append("]")
    case .boolean(let value):
      result.append(value ? "true" : "false")
    case .null:
      result.append("null")
    }
  }
}
