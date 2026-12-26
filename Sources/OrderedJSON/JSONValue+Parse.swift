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
/// The parser walks the input bytes once, building values as it goes. Object keys keep their
/// source order, so the resulting value reflects the document's declared structure exactly.
///
/// The parser borrows its input as an `UnsafeBufferPointer<UInt8>` so the
/// caller controls the storage lifetime and we avoid copying the whole
/// document into an `Array` — relevant for large payloads.
///
/// Code on the common path takes a position and returns the next one, so that the position can
/// stay in a register. Escapes, malformed input and other uncommon cases use `index` instead.
struct JSONParser: ~Copyable {
  private let bytes: UnsafeBufferPointer<UInt8>
  private var index = 0
  private var keyCache: KeyCache
  private var shapes = ObjectShapes()
  /// The number of nonempty objects seen so far.
  private var objectCount = 0

  init(bytes: UnsafeBufferPointer<UInt8>) {
    self.bytes = bytes
    keyCache = KeyCache(bytes: bytes)
  }

  /// Looking for repeated members only pays off in documents with a fair number of objects.
  private var expectsRepeatedMembers: Bool { objectCount > 8 }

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
    let start = skipWhitespace(from: 0)
    guard start < bytes.count else {
      throw error("Unexpected end of input", at: start)
    }
    let (value, afterValue) = try parseValueWithScratch(at: start)
    let end = skipWhitespace(from: afterValue)
    if end < bytes.count {
      throw error("Unexpected trailing data", at: end)
    }
    return value
  }

  // MARK: - Lexical helpers

  @inline(__always)
  private func peek(at position: Int) -> UInt8? {
    position < bytes.count ? bytes[position] : nil
  }

  /// The eight bytes at `position`, first byte in the lowest bits, unless the input ends sooner.
  @inline(__always)
  private func word(at position: Int) -> UInt64? {
    guard position + 8 <= bytes.count else { return nil }
    let pointer = UnsafeRawPointer(bytes.baseAddress.unsafelyUnwrapped) + position
    return UInt64(littleEndian: pointer.loadUnaligned(as: UInt64.self))
  }

  /// The position of the first character at or after `position` that is not whitespace.
  @inline(__always)
  private func skipWhitespace(from position: Int) -> Int {
    // Every whitespace character sorts before every character that can start or follow a token.
    guard position < bytes.count, bytes[position] <= Self.space else { return position }
    return skipWhitespaceRun(from: position)
  }

  private func skipWhitespaceRun(from position: Int) -> Int {
    var i = position
    while i < bytes.count {
      let b = bytes[i]
      guard b == Self.space || b == Self.tab || b == Self.lf || b == Self.cr else { break }
      i += 1
      // Indentation is by far the longest run of whitespace in pretty-printed documents.
      while let word = word(at: i) {
        let others = word ^ 0x2020_2020_2020_2020
        guard others == 0 else {
          i += others.trailingZeroBitCount / 8
          break
        }
        i += 8
      }
    }
    return i
  }

  /// The position of the first character at or after `position` that is not a digit.
  @inline(__always)
  private func skipDigits(from position: Int) -> Int {
    var i = position
    while let word = word(at: i) {
      // Digits become 0 to 9, which the addition leaves below 0x80. Larger values may carry
      // into the byte above them, but the lowest flagged byte is always exact.
      let digits = word ^ 0x3030_3030_3030_3030
      let others = (digits &+ 0x7676_7676_7676_7676 | digits) & 0x8080_8080_8080_8080
      guard others == 0 else { return i + others.trailingZeroBitCount / 8 }
      i += 8
    }
    while let b = peek(at: i), b >= Self.zero, b <= Self.nine { i += 1 }
    return i
  }

  // MARK: - Dispatch

  /// Small documents fit in stack memory while they are parsed.
  private mutating func parseValueWithScratch(at start: Int) throws -> (JSONValue, end: Int) {
    try withUnsafeTemporaryAllocation(of: JSONValue.self, capacity: 32) { values in
      try withUnsafeTemporaryAllocation(of: JSONKey.self, capacity: 32) { keys in
        try withUnsafeTemporaryAllocation(of: Frame.self, capacity: 16) { frames in
          try parseValue(
            at: start,
            values: ParserStack(scratch: values),
            keys: ParserStack(scratch: keys),
            frames: ParserStack(scratch: frames)
          )
        }
      }
    }
  }

  /// Completed children of all open containers wait in `values` and `keys`. That lets each
  /// container be created once with its exact size, instead of growing (and, for objects,
  /// rehashing) as members arrive.
  private mutating func parseValue(
    at start: Int,
    values: consuming ParserStack<JSONValue>,
    keys: consuming ParserStack<JSONKey>,
    frames: consuming ParserStack<Frame>
  ) throws -> (JSONValue, end: Int) {
    var i = start
    while true {
      i = skipWhitespace(from: i)
      guard i < bytes.count else {
        throw error("Unexpected end of input while reading value", at: i)
      }
      let b = bytes[i]
      var value: JSONValue
      switch b {
      case Self.quote:
        let string: String
        (string, i) = try parseString(at: i)
        value = .string(string)
      case Self.minus, Self.zero ... Self.nine:
        let start = i
        i = try skipNumber(at: start)
        value = .numberLiteral(
          JSONNumberLiteral(
            validated: JSONNumberToken(
              validated: UnsafeBufferPointer(rebasing: bytes[start...]),
              count: i - start
            )
          )
        )
      case Self.openBrace, Self.openBracket:
        i += 1
        // Report depth errors just after the opening delimiter, as before.
        guard frames.count < Self.maxDepth else {
          throw error("Maximum nesting depth (\(Self.maxDepth)) exceeded", at: i)
        }
        i = skipWhitespace(from: i)
        if b == Self.openBrace {
          guard peek(at: i) == Self.closeBrace else {
            objectCount += 1
            let key: JSONKey
            (key, i) = try parseObjectKey(at: i)
            keys.push(key)
            frames.push(Frame(base: values.count, isObject: true))
            continue
          }
          value = .object([:])
        } else {
          guard peek(at: i) == Self.closeBracket else {
            frames.push(Frame(base: values.count, isObject: false))
            continue
          }
          value = .array([])
        }
        i += 1
      case Self.lowerT:
        i = try skipLiteral("true", at: i)
        value = .boolean(true)
      case Self.lowerF:
        i = try skipLiteral("false", at: i)
        value = .boolean(false)
      case Self.lowerN:
        i = try skipLiteral("null", at: i)
        value = .null
      default:
        throw error("Unexpected character '\(printable(b))'", at: i)
      }

      // A completed child is attached to its parent; closed parents become
      // the next child to attach, without recursively returning through them.
      while let frame = frames.top {
        values.push(value)
        i = skipWhitespace(from: i)
        guard i < bytes.count else {
          throw error(
            frame.isObject
              ? "Unexpected end of input inside object" : "Unexpected end of input inside array",
            at: i
          )
        }
        if bytes[i] == Self.comma {
          i += 1
          if frame.isObject {
            let key: JSONKey
            (key, i) = try parseObjectKey(at: i)
            keys.push(key)
          }
          break
        }
        guard bytes[i] == (frame.isObject ? Self.closeBrace : Self.closeBracket) else {
          throw error(
            frame.isObject ? "Expected ',' or '}' in object" : "Expected ',' or ']' in array",
            at: i
          )
        }
        i += 1
        frames.pop()
        let count = values.count - frame.base
        value =
          frame.isObject
          ? .object(popObject(keys: &keys, values: &values, count: count))
          : .array(values.popArray(count))
      }
      if frames.count == 0 {
        return (value, i)
      }
    }
  }

  // MARK: - Objects

  /// Parses a key and the colon after it.
  @inline(__always)
  private mutating func parseObjectKey(at position: Int) throws -> (JSONKey, end: Int) {
    var i = skipWhitespace(from: position)
    guard peek(at: i) == Self.quote else {
      throw error("Expected string key in object", at: i)
    }
    let key: JSONKey
    (key, i) = try parseKeyString(at: i)
    i = skipWhitespace(from: i)
    guard i < bytes.count else {
      throw error("Unexpected end of input", at: i)
    }
    guard bytes[i] == Self.colon else {
      throw error("Expected ':' but found '\(printable(bytes[i]))'", at: i)
    }
    return (key, i + 1)
  }

  @inline(__always)
  private mutating func parseKeyString(at position: Int) throws -> (JSONKey, end: Int) {
    guard expectsRepeatedMembers else {
      let (string, end) = try parseString(at: position)
      return (JSONKey(string), end)
    }
    let start = position + 1
    if let (key, end) = keyCache.predictedKey(at: start) {
      return (key, end + 1)
    }
    let end = scanPlainRun(from: start)
    guard end < bytes.count, bytes[end] == Self.quote else {
      let (string, end) = try parseString(at: position)
      return (JSONKey(string), end)
    }
    return (keyCache.key(at: start, length: end - start), end + 1)
  }

  /// Moves the top `count` keys and values into a new object.
  private mutating func popObject(
    keys: inout ParserStack<JSONKey>,
    values: inout ParserStack<JSONValue>,
    count: Int
  ) -> JSONValue.Object {
    let keys = keys.pop(count)
    let values = values.pop(count)
    return expectsRepeatedMembers
      ? shapes.makeObject(keys: keys, values: values, count: count)
      : ObjectShapes.makeUniqueObject(keys: keys, values: values, count: count)
  }

  // MARK: - Literals

  private func skipLiteral(_ literal: StaticString, at position: Int) throws -> Int {
    let count = literal.utf8CodeUnitCount
    guard position + count <= bytes.count else {
      throw error("Unexpected end of input while reading literal '\(literal)'", at: position)
    }
    let expected = literal.utf8Start
    for offset in 0 ..< count where bytes[position + offset] != expected[offset] {
      throw error("Invalid literal — expected '\(literal)'", at: position + offset)
    }
    return position + count
  }

  // MARK: - Strings

  /// Parses a JSON string starting at the leading quote. Returns the decoded
  /// Swift string with all escape sequences resolved.
  ///
  /// Strings made only of well-formed UTF-8 without escapes are the common case
  /// and are copied from the input in one step. Anything else continues in a
  /// byte buffer, where escapes and (leniently accepted) overlong sequences are
  /// re-encoded canonically.
  private mutating func parseString(at position: Int) throws -> (String, end: Int) {
    let start = position + 1
    let end = scanPlainRun(from: start)
    if end < bytes.count, bytes[end] == Self.quote {
      let string = String(
        decoding: UnsafeBufferPointer(rebasing: bytes[start ..< end]),
        as: UTF8.self
      )
      return (string, end + 1)
    }
    index = end
    let string = try parseEscapedString(plainPrefix: start ..< end)
    return (string, index)
  }

  /// Continues at `index`, which is where the plain prefix of the string ends.
  private mutating func parseEscapedString(plainPrefix: Range<Int>) throws -> String {
    var buffer: [UInt8] = []
    buffer.reserveCapacity(plainPrefix.count + 32)
    buffer.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[plainPrefix]))
    while true {
      guard index < bytes.count else {
        throw error("Unterminated string", at: index)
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
        throw error(
          "Unescaped control character (0x\(String(b, radix: 16))) in string",
          at: index
        )
      default:
        // Only lead bytes of sequences that need the lenient decoder stop a run.
        Self.appendUTF8(try decodeUTF8Scalar(), to: &buffer)
      }
      let end = scanPlainRun(from: index)
      buffer.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[index ..< end]))
      index = end
    }
  }

  /// Returns the position of the first byte at or after `position` that cannot be
  /// copied verbatim into a string: a quote, a backslash, a control character,
  /// or the start of anything other than a well-formed UTF-8 sequence.
  @inline(__always)
  private func scanPlainRun(from position: Int) -> Int {
    var i = position
    while let word = word(at: i) {
      let special = Self.specialBytes(in: word)
      guard special == 0 else {
        i += special.trailingZeroBitCount / 8
        // Usually the closing quote.
        return bytes[i] < 0x80 ? i : scanMixedRun(from: i)
      }
      i += 8
    }
    return scanMixedRun(from: i)
  }

  /// Handles text outside ASCII and the last few bytes of the input.
  private func scanMixedRun(from position: Int) -> Int {
    let count = bytes.count
    var i = position
    while i < count {
      let b = bytes[i]
      if b < 0x80 {
        if b == Self.quote || b == Self.backslash || b < 0x20 { return i }
        i += 1
        while let word = word(at: i) {
          let special = Self.specialBytes(in: word)
          guard special == 0 else {
            i += special.trailingZeroBitCount / 8
            break
          }
          i += 8
        }
        continue
      }
      guard let length = wellFormedSequenceLength(at: i) else { return i }
      i += length
    }
    return i
  }

  /// Sets the top bit of the bytes that are a quote, a backslash, a control character, or not
  /// ASCII.
  ///
  /// Each subtraction borrows, and so sets the top bit, exactly for the bytes it looks for.
  /// A borrow can also flag bytes above a match, but never those below, so the lowest flag is
  /// always exact.
  @inline(__always)
  private static func specialBytes(in word: UInt64) -> UInt64 {
    let ones: UInt64 = 0x0101_0101_0101_0101
    let control = word &- (ones &* 0x20)
    let quotes = (word ^ (ones &* UInt64(quote))) &- ones
    let backslashes = (word ^ (ones &* UInt64(backslash))) &- ones
    return (word | control | quotes | backslashes) & (ones &* 0x80)
  }

  /// The length of the well-formed (shortest form, no surrogates, at most
  /// U+10FFFF) UTF-8 sequence that starts at a non-ASCII byte, or `nil`.
  @inline(__always)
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
      throw error("Invalid UTF-8 leading byte", at: index)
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
      throw error("Invalid UTF-8 leading byte", at: index)
    }
    guard index + length <= bytes.count else {
      throw error("Truncated UTF-8 sequence", at: index)
    }
    for i in 1 ..< length {
      let b = bytes[index + i]
      if b & 0xC0 != 0x80 {
        throw error("Invalid UTF-8 continuation byte", at: index)
      }
      value = (value << 6) | UInt32(b & 0x3F)
    }
    index += length
    guard let scalar = Unicode.Scalar(value) else {
      throw error(
        "Invalid UTF-8 scalar value U+\(String(value, radix: 16, uppercase: true))",
        at: index
      )
    }
    return scalar
  }

  private mutating func parseEscape(into buffer: inout [UInt8]) throws {
    guard index < bytes.count else {
      throw error("Unexpected end of input after backslash", at: index)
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
      throw error("Invalid escape character '\\\\(printable(b))'", at: index)
    }
  }

  /// Reads `XXXX` after `\u`, handling UTF-16 surrogate pairs.
  private mutating func parseUnicodeEscape() throws -> Unicode.Scalar {
    let high = try readHex4()
    if (0xD800 ... 0xDBFF).contains(high) {
      // High surrogate — must be followed by `\uXXXX` low surrogate.
      guard index + 1 < bytes.count, bytes[index] == Self.backslash, bytes[index + 1] == Self.lowerU
      else {
        throw error("Unpaired UTF-16 high surrogate", at: index)
      }
      index += 2
      let low = try readHex4()
      guard (0xDC00 ... 0xDFFF).contains(low) else {
        throw error("Invalid UTF-16 low surrogate", at: index)
      }
      let codepoint = 0x10000 + ((high - 0xD800) << 10) + (low - 0xDC00)
      guard let scalar = Unicode.Scalar(codepoint) else {
        throw error("Invalid surrogate-pair code point", at: index)
      }
      return scalar
    }
    if (0xDC00 ... 0xDFFF).contains(high) {
      throw error("Unpaired UTF-16 low surrogate", at: index)
    }
    guard let scalar = Unicode.Scalar(high) else {
      throw error("Invalid \\u escape value", at: index)
    }
    return scalar
  }

  private mutating func readHex4() throws -> UInt32 {
    guard index + 4 <= bytes.count else {
      throw error("Truncated \\u escape", at: index)
    }
    var value: UInt32 = 0
    for _ in 0 ..< 4 {
      let b = bytes[index]
      let digit: UInt32
      switch b {
      case Self.zero ... Self.nine: digit = UInt32(b - Self.zero)
      case Self.lowerA ... Self.lowerF: digit = UInt32(b - Self.lowerA + 10)
      case Self.upperA ... Self.upperF: digit = UInt32(b - Self.upperA + 10)
      default: throw error("Invalid hex digit '\(printable(b))' in \\u escape", at: index)
      }
      value = (value << 4) | digit
      index += 1
    }
    return value
  }

  // MARK: - Numbers

  /// Checks the number that starts at `position` and returns the position after it.
  private func skipNumber(at position: Int) throws -> Int {
    var i = position
    if bytes[i] == Self.minus { i += 1 }

    // Integer part.
    let integer = i
    i = skipDigits(from: integer)
    guard i > integer else {
      throw error("Expected digit in number", at: i)
    }
    // RFC 8259: leading zeros are not allowed (e.g. "01" is invalid).
    if bytes[integer] == Self.zero, i > integer + 1 {
      throw error("Leading zeros are not allowed in numbers", at: integer + 1)
    }

    // Fraction part.
    if peek(at: i) == Self.period {
      let fraction = i + 1
      i = skipDigits(from: fraction)
      guard i > fraction else {
        throw error("Expected digit after decimal point", at: i)
      }
    }

    // Exponent part.
    if let b = peek(at: i), b == Self.lowerE || b == Self.upperE {
      i += 1
      if let sign = peek(at: i), sign == Self.plus || sign == Self.minus { i += 1 }
      let exponent = i
      i = skipDigits(from: exponent)
      guard i > exponent else {
        throw error("Expected digit in exponent", at: i)
      }
    }
    return i
  }

  // MARK: - Errors

  private func error(_ message: String, at position: Int) -> JSONParseError {
    let (line, column) = positionForOffset(position)
    return JSONParseError(message: message, byteOffset: position, line: line, column: column)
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
