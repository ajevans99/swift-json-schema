import Foundation

/// A growing buffer of output bytes.
///
/// Callers may write past ``count`` within the space they reserved, which lets them store whole
/// words and keep only the bytes that they need.
struct ByteWriter: ~Copyable {
  // `count` changes with every append. Next to `capacity`, both would be loaded as one pair,
  // which has to wait for the preceding store to `count` to reach the cache.
  private(set) var count = 0
  private var base: UnsafeMutableRawPointer
  private var capacity: Int

  init(capacity: Int) {
    self.capacity = capacity
    base = .allocate(byteCount: capacity, alignment: 8)
  }

  deinit {
    base.deallocate()
  }

  var bytes: UnsafeRawBufferPointer { UnsafeRawBufferPointer(start: base, count: count) }

  /// Returns the end of the output, followed by at least `space` writable bytes.
  @inline(__always)
  private mutating func reserve(_ space: Int) -> UnsafeMutableRawPointer {
    if capacity - count < space { grow(space) }
    return base + count
  }

  @inline(never)
  private mutating func grow(_ space: Int) {
    capacity = max(capacity * 2, count + space)
    let larger = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 8)
    larger.copyMemory(from: base, byteCount: count)
    base.deallocate()
    base = larger
  }

  @inline(__always)
  mutating func append(_ byte: UInt8) {
    reserve(1).storeBytes(of: byte, as: UInt8.self)
    count += 1
  }

  mutating func append(_ bytes: UnsafeRawBufferPointer) {
    guard let start = bytes.baseAddress else { return }
    reserve(bytes.count).copyMemory(from: start, byteCount: bytes.count)
    count += bytes.count
  }

  mutating func append(_ literal: StaticString) {
    append(UnsafeRawBufferPointer(start: literal.utf8Start, count: literal.utf8CodeUnitCount))
  }

  mutating func append(_ number: JSONNumberToken) {
    switch number {
    case .packed(let number):
      count += number.write(to: reserve(PackedNumber.capacity))
    case .text(var text):
      text.withUTF8 { append(UnsafeRawBufferPointer($0)) }
    }
  }

  mutating func appendText(_ string: String) {
    var string = string
    string.withUTF8 { append(UnsafeRawBufferPointer($0)) }
  }

  /// Appends the ``JSONValue/description`` of a value, which looks like JSON without escapes.
  mutating func appendDescription(of value: JSONValue) {
    switch value {
    case .string(let string):
      append(0x22)
      appendText(string)
      append(0x22)
    case .numberLiteral(let number):
      append(number.token)
    case .object(let members):
      append(0x7B)
      for position in 0 ..< members.count {
        append(position == 0 ? "\"" : ", \"")
        appendText(members.keys[position].rawValue)
        append("\": ")
        appendDescription(of: members.values[position])
      }
      append(0x7D)
    case .array(let elements):
      append(0x5B)
      for position in elements.indices {
        if position > 0 { append(", ") }
        appendDescription(of: elements[position])
      }
      append(0x5D)
    case .boolean(let value):
      append(value ? "true" : "false")
    case .null:
      append("null")
    }
  }

  /// Appends a string literal, escaping only what JSON requires.
  mutating func appendQuoted(_ string: String) {
    var string = string
    string.withUTF8 { utf8 in
      // Two quotes, and room for copying in whole words.
      let start = reserve(utf8.count + 2 + 8)
      start.storeBytes(of: 0x22, as: UInt8.self)
      if Self.copyUnlessEscaped(utf8, to: start + 1) {
        start.storeBytes(of: 0x22, toByteOffset: utf8.count + 1, as: UInt8.self)
        count += utf8.count + 2
      } else {
        count += 1
        appendEscaped(utf8)
        append(0x22)
      }
    }
  }

  /// Copies text that needs no escaping, which is nearly all text. Otherwise returns `false`.
  /// Up to eight bytes after the copy are overwritten.
  @inline(__always)
  private static func copyUnlessEscaped(
    _ utf8: UnsafeBufferPointer<UInt8>,
    to destination: UnsafeMutableRawPointer
  ) -> Bool {
    let length = utf8.count
    guard length > 0 else { return true }
    let source = UnsafeRawPointer(utf8.baseAddress.unsafelyUnwrapped)
    if length < 8 {
      var word: UInt64 = 0
      if length >= 4 {
        // The two halves overlap unless there are eight bytes.
        let end = source.loadUnaligned(fromByteOffset: length - 4, as: UInt32.self)
        word = UInt64(UInt32(littleEndian: source.loadUnaligned(as: UInt32.self)))
        word |= UInt64(UInt32(littleEndian: end)) &<< UInt64((length - 4) * 8)
      } else {
        for offset in 0 ..< length { word |= UInt64(utf8[offset]) &<< UInt64(offset * 8) }
      }
      let unused: UInt64 = .max &<< UInt64(length * 8)
      guard escapedBytes(in: word) & ~unused == 0 else { return false }
      destination.storeBytes(of: word.littleEndian, as: UInt64.self)
      return true
    }
    func copyWord(at offset: Int) -> Bool {
      let word = source.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
      destination.storeBytes(of: word, toByteOffset: offset, as: UInt64.self)
      return escapedBytes(in: UInt64(littleEndian: word)) == 0
    }
    var offset = 0
    while offset + 8 < length {
      guard copyWord(at: offset) else { return false }
      offset += 8
    }
    return copyWord(at: length - 8)
  }

  /// Sets the top bit of the quotes, backslashes and control characters in a word.
  ///
  /// A borrow can also flag bytes above a match, but there are no flags without a match.
  @inline(__always)
  private static func escapedBytes(in word: UInt64) -> UInt64 {
    let ones: UInt64 = 0x0101_0101_0101_0101
    let quotes = word ^ (ones &* 0x22)
    let backslashes = word ^ (ones &* 0x5C)
    let flags =
      (word &- ones &* 0x20) & ~word
      | (quotes &- ones) & ~quotes
      | (backslashes &- ones) & ~backslashes
    return flags & (ones &* 0x80)
  }

  private mutating func appendEscaped(_ utf8: UnsafeBufferPointer<UInt8>) {
    var runStart = 0
    for i in 0 ..< utf8.count {
      let b = utf8[i]
      guard b < 0x20 || b == 0x22 || b == 0x5C else { continue }
      append(UnsafeRawBufferPointer(UnsafeBufferPointer(rebasing: utf8[runStart ..< i])))
      runStart = i + 1
      switch b {
      case 0x22: append("\\\"")
      case 0x5C: append("\\\\")
      case 0x0A: append("\\n")
      case 0x0D: append("\\r")
      case 0x09: append("\\t")
      case 0x08: append("\\b")
      case 0x0C: append("\\f")
      default:
        append("\\u00")
        let digits: StaticString = "0123456789abcdef"
        append(digits.utf8Start[Int(b >> 4)])
        append(digits.utf8Start[Int(b & 0x0F)])
      }
    }
    append(UnsafeRawBufferPointer(UnsafeBufferPointer(rebasing: utf8[runStart...])))
  }
}
