import Foundation
import OrderedCollections

/// Errors thrown by ``JSONValue/parse(_:)`` when the input is not valid JSON.
public struct JSONParseError: Error, Equatable, Sendable {
  /// A short human-readable description of what went wrong.
  public let message: String
  /// The byte offset (0-based) where the error was detected.
  public let byteOffset: Int
  /// The 1-based line number where the error was detected. Lines are
  /// counted in UTF-8 bytes; both `\n` and `\r\n` advance the counter
  /// (the latter is treated as a single newline so `column` is computed
  /// from the byte after the `\n`).
  public let line: Int
  /// The 1-based column number where the error was detected, measured in
  /// UTF-8 *bytes* — not Unicode scalars or grapheme clusters. This
  /// matches the byte-offset semantics of `byteOffset` and is the cheapest
  /// thing to compute from the parser's position.
  public let column: Int

  public init(message: String, byteOffset: Int, line: Int, column: Int) {
    self.message = message
    self.byteOffset = byteOffset
    self.line = line
    self.column = column
  }
}

extension JSONValue {
  /// Parses a JSON document into a ``JSONValue``, preserving the declared key
  /// order of every object.
  ///
  /// Conforms to RFC 8259. Unlike Foundation's `JSONDecoder`, the order of
  /// keys in each parsed object matches the order they appear in the source
  /// bytes — which makes ``serialized(options:)`` of a parsed value
  /// byte-stable round-trip with the input on a per-key-order basis.
  ///
  /// Implementation notes:
  ///
  /// - Top-level scalars (`null`, booleans, numbers, strings) are accepted
  ///   per the 2017 erratum to RFC 7159 (now required by RFC 8259), matching
  ///   `JSONSerialization.allowFragments` semantics.
  /// - Numbers retain their original token as a ``JSONNumberLiteral``, without
  ///   rounding or imposing the range of a Swift numeric type.
  /// - Duplicate keys in an object are accepted; the **last** occurrence
  ///   wins on value *and* on position — the late-bound key appears at
  ///   the end of the iteration order, matching what a strict
  ///   "last-write-wins" implementation would emit.
  /// - The byte stream must be valid UTF-8. Other encodings or BOMs are
  ///   rejected.
  ///
  /// - Parameter data: A `Data` containing UTF-8-encoded JSON.
  /// - Returns: The parsed value.
  /// - Throws: ``JSONParseError`` on malformed input.
  public static func parse(_ data: Data) throws -> JSONValue {
    try data.withUnsafeBytes { rawBuffer -> JSONValue in
      let buffer = rawBuffer.bindMemory(to: UInt8.self)
      var parser = JSONParser(bytes: buffer)
      return try parser.parseDocument()
    }
  }

  /// Convenience overload for parsing a JSON `String` directly.
  public static func parse(_ string: String) throws -> JSONValue {
    var copy = string
    return try copy.withUTF8 { utf8 -> JSONValue in
      var parser = JSONParser(bytes: utf8)
      return try parser.parseDocument()
    }
  }
}

// MARK: - Internal parser

/// RFC 8259 streaming parser into ``JSONValue``.
///
/// The parser is intentionally small and self-contained. It walks the input
/// bytes once, building values as it goes. Object keys are appended to an
/// `OrderedDictionary` in source order, so the resulting value reflects the
/// document's declared structure exactly.
///
/// The parser borrows its input as an `UnsafeBufferPointer<UInt8>` so the
/// caller controls the storage lifetime and we avoid copying the whole
/// document into an `Array` — relevant for large payloads.
struct JSONParser {
  let bytes: UnsafeBufferPointer<UInt8>
  var index: Int = 0

  /// Hard limit on nested objects/arrays. Container frames live in an
  /// explicit stack so parsing does not consume call-stack space per level.
  /// The limit bounds that stack even for adversarially deep input.
  static let maxDepth: Int = 256

  /// An open object or array. Its completed children are the entries of the
  /// parser's value stack at and above `base`; an object has one pending key
  /// on the key stack for each of them.
  private struct Frame {
    let base: Int
    let isObject: Bool
  }

  // MARK: ASCII / control byte constants

  private static let space: UInt8 = 0x20
  private static let tab: UInt8 = 0x09
  private static let lf: UInt8 = 0x0A
  private static let cr: UInt8 = 0x0D
  private static let quote: UInt8 = 0x22  // "
  private static let backslash: UInt8 = 0x5C  // \
  private static let openBrace: UInt8 = 0x7B  // {
  private static let closeBrace: UInt8 = 0x7D  // }
  private static let openBracket: UInt8 = 0x5B  // [
  private static let closeBracket: UInt8 = 0x5D  // ]
  private static let comma: UInt8 = 0x2C  // ,
  private static let colon: UInt8 = 0x3A  // :
  private static let minus: UInt8 = 0x2D  // -
  private static let plus: UInt8 = 0x2B  // +
  private static let period: UInt8 = 0x2E  // .
  private static let zero: UInt8 = 0x30  // 0
  private static let nine: UInt8 = 0x39  // 9
  private static let lowerA: UInt8 = 0x61
  private static let lowerB: UInt8 = 0x62
  private static let lowerE: UInt8 = 0x65
  private static let lowerF: UInt8 = 0x66
  private static let lowerN: UInt8 = 0x6E
  private static let lowerR: UInt8 = 0x72
  private static let lowerT: UInt8 = 0x74
  private static let lowerU: UInt8 = 0x75
  private static let upperA: UInt8 = 0x41
  private static let upperE: UInt8 = 0x45
  private static let upperF: UInt8 = 0x46

  // MARK: - Top-level

  mutating func parseDocument() throws -> JSONValue {
    skipWhitespace()
    guard index < bytes.count else {
      throw error("Unexpected end of input")
    }
    let value = try parseValue()
    skipWhitespace()
    if index < bytes.count {
      throw error("Unexpected trailing data")
    }
    return value
  }

  // MARK: - Whitespace / position

  private mutating func skipWhitespace() {
    while index < bytes.count {
      let b = bytes[index]
      guard b == Self.space || b == Self.tab || b == Self.lf || b == Self.cr else {
        return
      }
      index += 1
    }
  }

  private func peek() -> UInt8? {
    index < bytes.count ? bytes[index] : nil
  }

  private mutating func expect(_ byte: UInt8) throws {
    guard index < bytes.count else {
      throw error("Unexpected end of input")
    }
    guard bytes[index] == byte else {
      throw error(
        "Expected '\(Character(UnicodeScalar(byte)))' but found '\(printable(bytes[index]))'"
      )
    }
    index += 1
  }

  // MARK: - Dispatch

  mutating func parseValue() throws -> JSONValue {
    var frames: [Frame] = []
    // Completed children of all open containers. Collecting them here lets each
    // container be created once with its exact size, instead of growing (and, for
    // objects, rehashing) as members arrive.
    var values: [JSONValue] = []
    var keys: [JSONKey] = []
    while true {
      skipWhitespace()
      guard let b = peek() else {
        throw error("Unexpected end of input while reading value")
      }
      var value: JSONValue
      switch b {
      case Self.openBrace, Self.openBracket:
        index += 1
        // Report depth errors just after the opening delimiter, as before.
        guard frames.count < Self.maxDepth else {
          throw error("Maximum nesting depth (\(Self.maxDepth)) exceeded")
        }
        skipWhitespace()
        if b == Self.openBrace {
          guard peek() == Self.closeBrace else {
            keys.append(try parseObjectKey())
            frames.append(Frame(base: values.count, isObject: true))
            continue
          }
          index += 1
          value = .object([:])
        } else {
          guard peek() == Self.closeBracket else {
            frames.append(Frame(base: values.count, isObject: false))
            continue
          }
          index += 1
          value = .array([])
        }
      case Self.quote: value = .string(try parseString())
      case Self.lowerT, Self.lowerF: value = try parseBool()
      case Self.lowerN: value = try parseNull()
      case Self.minus, Self.zero ... Self.nine: value = try parseNumber()
      default:
        throw error("Unexpected character '\(printable(b))'")
      }

      // A completed child is attached to its parent; closed parents become
      // the next child to attach, without recursively returning through them.
      while let frame = frames.last {
        values.append(value)
        skipWhitespace()
        let closer = frame.isObject ? Self.closeBrace : Self.closeBracket
        switch peek() {
        case Self.comma:
          index += 1
          if frame.isObject {
            keys.append(try parseObjectKey())
          }
          break
        case closer:
          index += 1
          frames.removeLast()
          value =
            frame.isObject
            ? Self.makeObject(values: &values, keys: &keys, base: frame.base)
            : Self.makeArray(values: &values, base: frame.base)
          continue
        case nil:
          throw error(
            frame.isObject
              ? "Unexpected end of input inside object" : "Unexpected end of input inside array"
          )
        default:
          throw error(
            frame.isObject ? "Expected ',' or '}' in object" : "Expected ',' or ']' in array"
          )
        }
        break
      }
      if frames.isEmpty {
        return value
      }
    }
  }

  /// Moves the children above `base` into a new array.
  private static func makeArray(values: inout [JSONValue], base: Int) -> JSONValue {
    let count = values.count - base
    // Short arrays, such as coordinate pairs, are common enough for a literal to pay off.
    switch count {
    case 1:
      return .array([values.removeLast()])
    case 2:
      let second = values.removeLast()
      return .array([values.removeLast(), second])
    case 3:
      let third = values.removeLast()
      let second = values.removeLast()
      return .array([values.removeLast(), second, third])
    default:
      break
    }
    var array: [JSONValue] = []
    array.reserveCapacity(count)
    values.withUnsafeMutableBufferPointer { source in
      for offset in 0 ..< count {
        var value = JSONValue.null
        swap(&value, &source[base + offset])
        array.append(value)
      }
    }
    values.removeLast(count)
    return .array(array)
  }

  /// Moves the children above `base`, with the keys pending for them, into a
  /// new object. When a key repeats, the last occurrence wins on position too.
  private static func makeObject(
    values: inout [JSONValue],
    keys: inout [JSONKey],
    base: Int
  ) -> JSONValue {
    let count = values.count - base
    let keyBase = keys.count - count
    var object = JSONValue.Object(minimumCapacity: count)
    values.withUnsafeMutableBufferPointer { values in
      keys.withUnsafeMutableBufferPointer { keys in
        for offset in 0 ..< count {
          var key = JSONKey("")
          var value = JSONValue.null
          swap(&key, &keys[keyBase + offset])
          swap(&value, &values[base + offset])
          if object.updateValue(value, forKey: key) != nil {
            object.removeValue(forKey: key)
            object[key] = value
          }
        }
      }
    }
    values.removeLast(count)
    keys.removeLast(count)
    return .object(object)
  }

  // MARK: - Structure

  private mutating func parseObjectKey() throws -> JSONKey {
    skipWhitespace()
    guard peek() == Self.quote else {
      throw error("Expected string key in object")
    }
    let key = try parseString()
    skipWhitespace()
    try expect(Self.colon)
    return JSONKey(key)
  }

  // MARK: - Literals

  mutating func parseNull() throws -> JSONValue {
    try matchLiteral("null")
    return .null
  }

  mutating func parseBool() throws -> JSONValue {
    guard peek() == Self.lowerT else {
      try matchLiteral("false")
      return .boolean(false)
    }
    try matchLiteral("true")
    return .boolean(true)
  }

  private mutating func matchLiteral(_ literal: StaticString) throws {
    let count = literal.utf8CodeUnitCount
    guard index + count <= bytes.count else {
      throw error("Unexpected end of input while reading literal '\(literal)'")
    }
    let expected = literal.utf8Start
    for offset in 0 ..< count {
      if bytes[index] != expected[offset] {
        throw error("Invalid literal — expected '\(literal)'")
      }
      index += 1
    }
  }

  // MARK: - Strings

  /// Parses a JSON string starting at the leading quote. Returns the decoded
  /// Swift string with all escape sequences resolved.
  ///
  /// Strings made only of well-formed UTF-8 without escapes are the common case
  /// and are copied from the input in one step. Anything else continues in a
  /// byte buffer, where escapes and (leniently accepted) overlong sequences are
  /// re-encoded canonically.
  mutating func parseString() throws -> String {
    try expect(Self.quote)
    let start = index
    var end = scanPlainRun(from: start)
    if end < bytes.count, bytes[end] == Self.quote {
      index = end + 1
      return String(decoding: UnsafeBufferPointer(rebasing: bytes[start ..< end]), as: UTF8.self)
    }

    var buffer: [UInt8] = []
    buffer.reserveCapacity(end - start + 32)
    buffer.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[start ..< end]))
    index = end
    while true {
      guard index < bytes.count else {
        throw error("Unterminated string")
      }
      let b = bytes[index]
      switch b {
      case Self.quote:
        index += 1
        return String(decoding: buffer, as: UTF8.self)
      case Self.backslash:
        index += 1
        try parseEscape(into: &buffer)
      case 0x00 ... 0x1F:
        throw error("Unescaped control character (0x\(String(b, radix: 16))) in string")
      default:
        // Only lead bytes of sequences that need the lenient decoder stop a run.
        Self.appendUTF8(try decodeUTF8Scalar(), to: &buffer)
      }
      end = scanPlainRun(from: index)
      buffer.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[index ..< end]))
      index = end
    }
  }

  /// Returns the offset of the first byte at or after `offset` that cannot be
  /// copied verbatim into a string: a quote, a backslash, a control character,
  /// or the start of anything other than a well-formed UTF-8 sequence.
  private func scanPlainRun(from offset: Int) -> Int {
    let count = bytes.count
    var i = offset
    while i < count {
      let b = bytes[i]
      if b < 0x80 {
        if b == Self.quote || b == Self.backslash || b < 0x20 { return i }
        i += 1
        continue
      }
      guard let length = wellFormedSequenceLength(at: i) else { return i }
      i += length
    }
    return i
  }

  /// The length of the well-formed (shortest form, no surrogates, at most
  /// U+10FFFF) UTF-8 sequence that starts at a non-ASCII byte, or `nil`.
  private func wellFormedSequenceLength(at i: Int) -> Int? {
    let count = bytes.count
    let lead = bytes[i]
    if lead < 0xC2 { return nil }
    if lead < 0xE0 {
      guard i + 1 < count, bytes[i + 1] & 0xC0 == 0x80 else { return nil }
      return 2
    }
    if lead < 0xF0 {
      guard i + 2 < count else { return nil }
      let b1 = bytes[i + 1]
      let lower: UInt8 = lead == 0xE0 ? 0xA0 : 0x80
      let upper: UInt8 = lead == 0xED ? 0x9F : 0xBF
      guard b1 >= lower, b1 <= upper, bytes[i + 2] & 0xC0 == 0x80 else { return nil }
      return 3
    }
    if lead < 0xF5 {
      guard i + 3 < count else { return nil }
      let b1 = bytes[i + 1]
      let lower: UInt8 = lead == 0xF0 ? 0x90 : 0x80
      let upper: UInt8 = lead == 0xF4 ? 0x8F : 0xBF
      guard b1 >= lower, b1 <= upper, bytes[i + 2] & 0xC0 == 0x80, bytes[i + 3] & 0xC0 == 0x80
      else { return nil }
      return 4
    }
    return nil
  }

  private static func appendUTF8(_ scalar: Unicode.Scalar, to buffer: inout [UInt8]) {
    let value = scalar.value
    switch value {
    case 0 ..< 0x80:
      buffer.append(UInt8(truncatingIfNeeded: value))
    case 0x80 ..< 0x800:
      buffer.append(UInt8(truncatingIfNeeded: 0xC0 | (value >> 6)))
      buffer.append(UInt8(truncatingIfNeeded: 0x80 | (value & 0x3F)))
    case 0x800 ..< 0x10000:
      buffer.append(UInt8(truncatingIfNeeded: 0xE0 | (value >> 12)))
      buffer.append(UInt8(truncatingIfNeeded: 0x80 | ((value >> 6) & 0x3F)))
      buffer.append(UInt8(truncatingIfNeeded: 0x80 | (value & 0x3F)))
    default:
      buffer.append(UInt8(truncatingIfNeeded: 0xF0 | (value >> 18)))
      buffer.append(UInt8(truncatingIfNeeded: 0x80 | ((value >> 12) & 0x3F)))
      buffer.append(UInt8(truncatingIfNeeded: 0x80 | ((value >> 6) & 0x3F)))
      buffer.append(UInt8(truncatingIfNeeded: 0x80 | (value & 0x3F)))
    }
  }

  /// Reads bytes for a single UTF-8 scalar starting at `bytes[index]`,
  /// advances `index`, and returns the decoded scalar. Rejects invalid UTF-8.
  private mutating func decodeUTF8Scalar() throws -> Unicode.Scalar {
    let lead = bytes[index]
    let length: Int
    var value: UInt32
    if lead < 0x80 {
      length = 1
      value = UInt32(lead)
    } else if lead < 0xC2 {
      throw error("Invalid UTF-8 leading byte")
    } else if lead < 0xE0 {
      length = 2
      value = UInt32(lead & 0x1F)
    } else if lead < 0xF0 {
      length = 3
      value = UInt32(lead & 0x0F)
    } else if lead < 0xF5 {
      length = 4
      value = UInt32(lead & 0x07)
    } else {
      throw error("Invalid UTF-8 leading byte")
    }
    guard index + length <= bytes.count else {
      throw error("Truncated UTF-8 sequence")
    }
    for i in 1 ..< length {
      let b = bytes[index + i]
      if b & 0xC0 != 0x80 {
        throw error("Invalid UTF-8 continuation byte")
      }
      value = (value << 6) | UInt32(b & 0x3F)
    }
    index += length
    guard let scalar = Unicode.Scalar(value) else {
      throw error("Invalid UTF-8 scalar value U+\(String(value, radix: 16, uppercase: true))")
    }
    return scalar
  }

  private mutating func parseEscape(into buffer: inout [UInt8]) throws {
    guard index < bytes.count else {
      throw error("Unexpected end of input after backslash")
    }
    let b = bytes[index]
    index += 1
    switch b {
    case Self.quote: buffer.append(0x22)
    case Self.backslash: buffer.append(0x5C)
    // Forward slash (`/`) — JSON spec lets implementations escape it.
    case 0x2F: buffer.append(0x2F)
    case Self.lowerB: buffer.append(0x08)
    case Self.lowerF: buffer.append(0x0C)
    case Self.lowerN: buffer.append(0x0A)
    case Self.lowerR: buffer.append(0x0D)
    case Self.lowerT: buffer.append(0x09)
    case Self.lowerU:
      Self.appendUTF8(try parseUnicodeEscape(), to: &buffer)
    default:
      throw error("Invalid escape character '\\\\(printable(b))'")
    }
  }

  /// Reads `XXXX` after `\u`, handling UTF-16 surrogate pairs.
  private mutating func parseUnicodeEscape() throws -> Unicode.Scalar {
    let high = try readHex4()
    if (0xD800 ... 0xDBFF).contains(high) {
      // High surrogate — must be followed by `\uXXXX` low surrogate.
      guard index + 1 < bytes.count, bytes[index] == Self.backslash, bytes[index + 1] == Self.lowerU
      else {
        throw error("Unpaired UTF-16 high surrogate")
      }
      index += 2
      let low = try readHex4()
      guard (0xDC00 ... 0xDFFF).contains(low) else {
        throw error("Invalid UTF-16 low surrogate")
      }
      let codepoint = 0x10000 + ((high - 0xD800) << 10) + (low - 0xDC00)
      guard let scalar = Unicode.Scalar(codepoint) else {
        throw error("Invalid surrogate-pair code point")
      }
      return scalar
    }
    if (0xDC00 ... 0xDFFF).contains(high) {
      throw error("Unpaired UTF-16 low surrogate")
    }
    guard let scalar = Unicode.Scalar(high) else {
      throw error("Invalid \\u escape value")
    }
    return scalar
  }

  private mutating func readHex4() throws -> UInt32 {
    guard index + 4 <= bytes.count else {
      throw error("Truncated \\u escape")
    }
    var value: UInt32 = 0
    for _ in 0 ..< 4 {
      let b = bytes[index]
      let digit: UInt32
      switch b {
      case Self.zero ... Self.nine: digit = UInt32(b - Self.zero)
      case Self.lowerA ... Self.lowerF: digit = UInt32(b - Self.lowerA + 10)
      case Self.upperA ... Self.upperF: digit = UInt32(b - Self.upperA + 10)
      default: throw error("Invalid hex digit '\(printable(b))' in \\u escape")
      }
      value = (value << 4) | digit
      index += 1
    }
    return value
  }

  // MARK: - Numbers

  mutating func parseNumber() throws -> JSONValue {
    let start = index

    if peek() == Self.minus {
      index += 1
    }

    // Integer part.
    guard let firstDigit = peek(), firstDigit >= Self.zero, firstDigit <= Self.nine else {
      throw error("Expected digit in number")
    }
    if firstDigit == Self.zero {
      index += 1
      // RFC 8259: leading zeros are not allowed (e.g. "01" is invalid).
      if let next = peek(), next >= Self.zero, next <= Self.nine {
        throw error("Leading zeros are not allowed in numbers")
      }
    } else {
      while let b = peek(), b >= Self.zero, b <= Self.nine { index += 1 }
    }

    // Fraction part.
    if peek() == Self.period {
      index += 1
      guard let b = peek(), b >= Self.zero, b <= Self.nine else {
        throw error("Expected digit after decimal point")
      }
      while let b = peek(), b >= Self.zero, b <= Self.nine { index += 1 }
    }

    // Exponent part.
    if let b = peek(), b == Self.lowerE || b == Self.upperE {
      index += 1
      if let s = peek(), s == Self.plus || s == Self.minus { index += 1 }
      guard let d = peek(), d >= Self.zero, d <= Self.nine else {
        throw error("Expected digit in exponent")
      }
      while let b = peek(), b >= Self.zero, b <= Self.nine { index += 1 }
    }

    let str = String(decoding: UnsafeBufferPointer(rebasing: bytes[start ..< index]), as: UTF8.self)
    return .numberLiteral(JSONNumberLiteral(validatedLiteral: str))
  }

  // MARK: - Errors

  private func error(_ message: String) -> JSONParseError {
    let (line, column) = positionForOffset(index)
    return JSONParseError(message: message, byteOffset: index, line: line, column: column)
  }

  /// Computes the 1-based line and 1-based byte-column for a given byte
  /// offset. Both `\n` and `\r\n` advance the line counter and reset the
  /// column. A bare `\r` (Mac-classic) is treated as a newline too.
  private func positionForOffset(_ offset: Int) -> (line: Int, column: Int) {
    var line = 1
    var column = 1
    let limit = min(offset, bytes.count)
    var i = 0
    while i < limit {
      let b = bytes[i]
      if b == Self.cr {
        line += 1
        column = 1
        // Treat \r\n as a single newline.
        if i + 1 < limit, bytes[i + 1] == Self.lf {
          i += 1
        }
      } else if b == Self.lf {
        line += 1
        column = 1
      } else {
        column += 1
      }
      i += 1
    }
    return (line, column)
  }

  private func printable(_ b: UInt8) -> String {
    if b >= 0x20, b < 0x7F {
      return String(UnicodeScalar(b))
    }
    return "\\x\(String(b, radix: 16, uppercase: false))"
  }
}
