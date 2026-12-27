import Foundation

///  JSON Pointer defines a string syntax for identifying a specific value within a JavaScript Object Notation (JSON) document.
/// https://datatracker.ietf.org/doc/html/rfc6901
public struct JSONPointer: Sendable, Hashable {
  package enum Component: Hashable, Sendable {
    case index(Int)
    case key(JSONKey)

    package static func key(_ value: String) -> Self { .key(JSONKey(value)) }
  }

  var path: [Component] = []

  public init() {}

  /// Creates a pointer, preserving each unescaped token exactly.
  ///
  /// Numeric tokens name object members when traversing objects. When traversing arrays,
  /// only `0` or an unsigned decimal index without leading zeroes can select an element.
  public init(from string: String) {
    var string = string
    if let path = string.withUTF8(Self.path(inASCII:)) {
      self.path = path
      return
    }

    let elements = string.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
    for element in elements {
      // https://datatracker.ietf.org/doc/html/rfc6901#section-4
      let unescaped = element.replacing("~1", with: "/").replacing("~0", with: "~")

      let component = Component.key(String(unescaped))
      if let index = component.arrayIndex {
        append(.index(index))
      } else {
        append(component)
      }
    }
  }

  init(path: [Component]) {
    self.path = path
  }

  /// Parses a pointer that only contains ASCII characters. In others, a slash can be part of a
  /// longer `Character`.
  private static func path(inASCII string: UnsafeBufferPointer<UInt8>) -> [Component]? {
    let slash = UInt8(ascii: "/")
    let tilde = UInt8(ascii: "~")
    var count = 0
    for character in string {
      if character >= 0x80 { return nil }
      if character == slash { count += 1 }
    }
    guard count > 0 else { return [] }

    var path: [Component] = []
    path.reserveCapacity(count)
    var rest = string[string.firstIndex(of: slash)!...]
    while !rest.isEmpty {
      let token = rest.dropFirst().prefix { $0 != slash }
      rest = rest[token.endIndex...]
      if let index = arrayIndex(token) {
        path.append(.index(index))
      } else if token.contains(tilde) {
        path.append(.key(unescape(token)))
      } else {
        path.append(.key(String(decoding: token, as: UTF8.self)))
      }
    }
    return path
  }

  private static func arrayIndex(_ token: Slice<UnsafeBufferPointer<UInt8>>) -> Int? {
    guard let first = token.first, first != UInt8(ascii: "0") || token.count == 1 else {
      return nil
    }
    var index = 0
    for digit in token {
      guard UInt8(ascii: "0") ... UInt8(ascii: "9") ~= digit else { return nil }
      let (tens, didOverflow) = index.multipliedReportingOverflow(by: 10)
      let (sum, didOverflowAgain) = tens.addingReportingOverflow(Int(digit - UInt8(ascii: "0")))
      if didOverflow || didOverflowAgain { return nil }
      index = sum
    }
    return index
  }

  // https://datatracker.ietf.org/doc/html/rfc6901#section-4
  private static func unescape(_ token: Slice<UnsafeBufferPointer<UInt8>>) -> String {
    var result: [UInt8] = []
    var iterator = token.makeIterator()
    var next = iterator.next()
    while let character = next {
      next = iterator.next()
      if character == UInt8(ascii: "~"), next == UInt8(ascii: "0") || next == UInt8(ascii: "1") {
        result.append(next == UInt8(ascii: "0") ? character : UInt8(ascii: "/"))
        next = iterator.next()
      } else {
        result.append(character)
      }
    }
    return String(decoding: result, as: UTF8.self)
  }

  mutating func append(_ component: Component) { path.append(component) }

  func appending(_ component: Component) -> JSONPointer {
    var pointer = self
    pointer.append(component)
    return pointer
  }

  /// Returns a new pointer created by appending the path components of another pointer.
  func appending(pointer other: JSONPointer) -> JSONPointer {
    guard !other.path.isEmpty else { return self }
    return JSONPointer(path: self.path + other.path)
  }

  /// Returns a new pointer created by appending what another one has after the base, or all of it
  /// if it doesn't start with that.
  func appending(pointer other: JSONPointer, relativeTo base: JSONPointer) -> JSONPointer {
    let rest = other.path.dropFirst(other.path.starts(with: base.path) ? base.path.count : 0)
    var path: [Component] = []
    path.reserveCapacity(self.path.count + rest.count)
    path.append(contentsOf: self.path)
    path.append(contentsOf: rest)
    return JSONPointer(path: path)
  }

  func dropLast() -> JSONPointer {
    guard path.count > 0 else { return self }

    var pointer = self
    pointer.path.removeLast()
    return pointer
  }

  var isRoot: Bool { path.isEmpty }

  /// Computes the relative JSONPointer from the current pointer to a base pointer.
  ///
  /// This function compares the current ``JSONPointer`` (`self`) to the given `base` pointer. If `base` is a prefix of `self`,
  /// the function returns a new JSONPointer that represents the remaining part of `self` after `base`.
  /// If `base` is not a prefix of `self`, the function returns the original pointer.
  ///
  /// - Parameter base: The base `JSONPointer` to compare against.
  /// - Returns: A new `JSONPointer` representing the relative path from `base` to `self`. If `base` is not a prefix, `self` is returned.
  ///
  /// # Example:
  /// ```swift
  /// let basePointer: JSONPointer = "/$defs/A"
  /// let fullPointer: JSONPointer = "/$defs/A/$defs/B"
  /// let relativePointer = fullPointer.relative(toBase: basePointer)
  /// print(relativePointer) // Output: "#/$defs/B"
  /// ```
  func relative(toBase base: JSONPointer) -> JSONPointer {
    guard self.path.count >= base.path.count else {
      return self
    }

    for (selfComponent, baseComponent) in zip(self.path, base.path)
    where selfComponent != baseComponent {
      return self
    }

    return JSONPointer(path: Array(path.dropFirst(base.path.count)))
  }

  func absoluteLocation(relativeTo baseURL: URL) -> URL? {
    let base = baseURL.withoutFragment ?? baseURL
    var components = URLComponents(url: base, resolvingAgainstBaseURL: true)
    components?.fragment = jsonPointerString
    return components?.url
  }
}

extension JSONPointer: ExpressibleByStringLiteral {
  public init(stringLiteral value: String) { self.init(from: value) }
}

extension JSONPointer {
  /// Creates a pointer from raw path components, performing the necessary escaping.
  public init(tokens: [String]) {
    self.init(from: JSONPointer.pointerString(from: tokens))
  }

  /// Builds a `#/...` fragment string from raw path components.
  public static func pointerString(from tokens: [String]) -> String {
    fragment(fromEncodedTokens: tokens.map(JSONPointer.escapeToken))
  }

  /// Whether a character of a token has to be escaped.
  @inline(__always)
  fileprivate static func isSpecial(_ character: UInt8) -> Bool {
    character == UInt8(ascii: "~") || character == UInt8(ascii: "/")
  }

  /// Escapes a single JSON Pointer token according to RFC 6901.
  public static func escapeToken(_ token: String) -> String {
    guard token.utf8.contains(where: isSpecial) else { return token }
    guard token.utf8.allSatisfy({ $0 < 0x80 }) else {
      // The special characters can be part of a longer `Character` here, which isn't escaped.
      return
        token
        .replacingOccurrences(of: "~", with: "~0")
        .replacingOccurrences(of: "/", with: "~1")
    }
    var escaped: [UInt8] = []
    escaped.reserveCapacity(token.utf8.count + 8)
    for character in token.utf8 {
      if isSpecial(character) {
        escaped.append(UInt8(ascii: "~"))
        escaped.append(character == UInt8(ascii: "~") ? UInt8(ascii: "0") : UInt8(ascii: "1"))
      } else {
        escaped.append(character)
      }
    }
    return String(decoding: escaped, as: UTF8.self)
  }

  private static func fragment(fromEncodedTokens tokens: [String]) -> String {
    guard !tokens.isEmpty else { return "#" }
    return "#/" + tokens.joined(separator: "/")
  }
}

extension JSONPointer: CustomStringConvertible, CustomDebugStringConvertible {
  /// A JSON Pointer string as defined by RFC 6901 (no leading `#`).
  public var jsonPointerString: String {
    guard !path.isEmpty else { return "" }
    var size = path.count
    var escapeCount = 0
    for component in path {
      guard case .key(let key) = component else {
        size += component.token.utf8.count
        continue
      }
      var name = key.rawValue
      name.withUTF8 { characters in
        size += characters.count
        for character in characters where JSONPointer.isSpecial(character) { escapeCount += 1 }
      }
    }

    // Appending to a string takes several times as long as writing its characters.
    return String(unsafeUninitializedCapacity: size + escapeCount) {
      var end = $0.baseAddress.unsafelyUnwrapped
      let start = end
      for component in path {
        end.initialize(to: UInt8(ascii: "/"))
        end += 1
        var token = escapeCount > 0 ? component.encodedFragment : component.token
        token.withUTF8 { characters in
          guard let first = characters.baseAddress else { return }
          end.initialize(from: first, count: characters.count)
          end += characters.count
        }
      }
      return end - start
    }
  }

  public var description: String {
    "#" + jsonPointerString
  }

  public var debugDescription: String { description }
}

extension JSONPointer.Component {
  fileprivate var token: String { key.rawValue }

  /// The member of an object that the component stands for.
  var key: JSONKey {
    switch self {
    case .index(let index): return JSONKey(String(index))
    case .key(let key): return key
    }
  }

  /// The element of an array that the component stands for, if it can.
  var arrayIndex: Int? {
    switch self {
    case .index(let index):
      return index >= 0 ? index : nil
    case .key(let key):
      guard let index = Int(key.rawValue), index >= 0, String(index) == key.rawValue else {
        return nil
      }
      return index
    }
  }

  // Parsed numeric tokens and object-key locations identify the same pointer.
  package static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.key == rhs.key
  }

  package func hash(into hasher: inout Hasher) {
    hasher.combine(key)
  }

  /// How the component appears in the string of a pointer.
  var encodedFragment: String {
    switch self {
    case .index(let int):
      return String(int)
    case .key(let string):
      return JSONPointer.escapeToken(string.rawValue)
    }
  }
}

extension JSONPointer: Codable {
  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    let string = try container.decode(String.self)
    self.init(from: string)
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(jsonPointerString)
  }
}

extension JSONValue {
  /// Resolves a pointer using exact object keys or RFC 6901 array indices.
  ///
  /// Returns `nil` for missing members, invalid or out-of-bounds array indices (including `-`),
  /// or traversal through a scalar value.
  public func value(at pointer: JSONPointer) -> JSONValue? {
    guard !pointer.path.isEmpty else { return self }

    var current: JSONValue = self

    for component in pointer.path {
      switch current {
      case .array(let array):
        guard let index = component.arrayIndex, array.indices.contains(index) else { return nil }
        current = array[index]
      case .object(let dictionary):
        guard let value = dictionary[component.token] else { return nil }
        current = value
      default:
        return nil
      }
    }

    return current
  }
}
