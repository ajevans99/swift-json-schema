/// The exact spelling of a validated JSON number.
///
/// JSON numbers are written with only 15 different characters, so a token of up to 32 characters
/// fits in 16 bytes at four bits each. That covers virtually every number in practice, including
/// 17-digit doubles, and saves a heap-allocated string for each one longer than 15 characters.
enum JSONNumberToken: Sendable {
  case packed(PackedNumber)
  case text(String)

  /// `text` must be a complete JSON number.
  init(validated text: String) {
    var text = text
    self = text.withUTF8 { JSONNumberToken(validated: $0, count: $0.count) }
  }

  /// `bytes` must start with a complete JSON number of `count` characters. It may be longer,
  /// which lets the number be read in larger steps.
  @inline(__always)
  init(validated bytes: UnsafeBufferPointer<UInt8>, count: Int) {
    if count <= PackedNumber.capacity {
      self = .packed(PackedNumber(bytes, count: count))
    } else {
      self = .text(String(decoding: UnsafeBufferPointer(rebasing: bytes[..<count]), as: UTF8.self))
    }
  }

  var text: String {
    switch self {
    case .packed(let number): return number.text
    case .text(let text): return text
    }
  }

  var isNegative: Bool {
    switch self {
    case .packed(let number): return number.first == PackedNumber.minus
    case .text(let text): return text.utf8.first == UInt8(ascii: "-")
    }
  }
}

/// Up to 32 characters of a JSON number at four bits each, first character in the lowest bits
/// of `low`.
struct PackedNumber: Sendable, Equatable {
  // Digits stand for themselves, and "+", "-" and "." keep the low four bits of their ASCII code.
  static let lowercaseE: UInt8 = 0xA
  static let plus: UInt8 = 0xB
  static let uppercaseE: UInt8 = 0xC
  static let minus: UInt8 = 0xD
  static let point: UInt8 = 0xE
  /// Fills the positions after the last character.
  static let end: UInt8 = 0xF

  static let capacity = 32

  private var low: UInt64
  private var high: UInt64

  /// `bytes` must start with a complete JSON number of `count` characters, at most `capacity`.
  @inline(__always)
  init(_ bytes: UnsafeBufferPointer<UInt8>, count: Int) {
    if bytes.count >= Self.capacity {
      let start = UnsafeRawPointer(bytes.baseAddress.unsafelyUnwrapped)
      low = Self.pack16(start)
      high = count > 16 ? Self.pack16(start + 16) : .max
    } else {
      // Too close to the end of the input to read whole words from it.
      (low, high) = withUnsafeTemporaryAllocation(of: UInt8.self, capacity: Self.capacity) {
        $0.initialize(repeating: 0)
        for offset in 0 ..< count { $0[offset] = bytes[offset] }
        let start = UnsafeRawPointer($0.baseAddress.unsafelyUnwrapped)
        return (Self.pack16(start), count > 16 ? Self.pack16(start + 16) : .max)
      }
    }
    // Whatever follows the number becomes `end`.
    if count < 16 {
      low |= .max &<< UInt64(count * 4)
    } else if count > 16, count < 32 {
      high |= .max &<< UInt64((count - 16) * 4)
    }
  }

  @inline(__always)
  private static func pack16(_ start: UnsafeRawPointer) -> UInt64 {
    pack8(start) | pack8(start + 8) << 32
  }

  /// Packs eight characters into the low 32 bits.
  @inline(__always)
  private static func pack8(_ start: UnsafeRawPointer) -> UInt64 {
    let ones: UInt64 = 0x0101_0101_0101_0101
    let bytes = UInt64(littleEndian: start.loadUnaligned(as: UInt64.self))
    // The only letters are "e" and "E", which both end in 5 and so need codes of their own.
    let letters = bytes >> 6 & ones
    let lowercase = letters & bytes >> 5
    var symbols = bytes & (ones &* 0xF) ^ letters &* 0x9 ^ lowercase &* 0x6
    symbols = (symbols | symbols >> 4) & 0x00FF_00FF_00FF_00FF
    symbols = (symbols | symbols >> 8) & 0x0000_FFFF_0000_FFFF
    return (symbols | symbols >> 16) & 0x0000_0000_FFFF_FFFF
  }

  /// The inverse of ``pack8(_:)``.
  @inline(__always)
  private static func unpack8(_ packed: UInt64) -> UInt64 {
    let ones: UInt64 = 0x0101_0101_0101_0101
    var symbols = packed & 0xFFFF_FFFF
    symbols = (symbols | symbols << 16) & 0x0000_FFFF_0000_FFFF
    symbols = (symbols | symbols << 8) & 0x00FF_00FF_00FF_00FF
    symbols = (symbols | symbols << 4) & (ones &* 0xF)
    // Digits start at 0x30 and punctuation at 0x20.
    let others = (symbols &+ ones &* 0x6) >> 4 & ones
    // Of the other codes, only those of the letters and "." are even, and "." has both middle bits.
    let letters = others & ~symbols & ~(symbols >> 1 & symbols >> 2)
    let lowercase = letters & symbols >> 1
    return symbols &+ (ones &* 0x30) &- others << 4 &+ letters &* 0x19 &+ lowercase &* 0x22
  }

  var first: UInt8 { UInt8(truncatingIfNeeded: low & 0xF) }

  private var count: Int {
    high == .max ? 16 - (~low).leadingZeroBitCount / 4 : 32 - (~high).leadingZeroBitCount / 4
  }

  /// Whether the number is written without a fraction or an exponent.
  var isPlainInteger: Bool {
    // The codes of ".", "e" and "E" are 0b1110, 0b1010 and 0b1100. No other code has the top bit
    // and one of the middle bits set, but not the lowest bit.
    func marks(_ word: UInt64) -> UInt64 {
      word >> 3 & (word >> 2 | word >> 1) & ~word & 0x1111_1111_1111_1111
    }
    return marks(low) | marks(high) == 0
  }

  /// The digits of a number with at most 16 characters and no exponent, read all at once.
  ///
  /// The number is its coefficient, which doesn't end with a zero, times a power of ten.
  var shortDecimal: (coefficient: UInt64, exponent: Int, digitCount: Int)? {
    guard high == .max else { return nil }
    var (digits, count) = unsignedSymbols

    var fractionCount = 0
    // All codes from 10 up have the top bit and one of the middle bits set.
    let others = digits >> 3 & (digits >> 2 | digits >> 1) & 0x1111_1111_1111_1111
    if others != 0 {
      let offset = UInt64(others.trailingZeroBitCount)
      guard digits >> offset & 0xF == UInt64(Self.point), others & (others &- 1) == 0 else {
        return nil
      }
      let integerPart: UInt64 = 1 &<< offset &- 1
      digits = digits & integerPart | digits >> 4 & ~integerPart
      count -= 1
      fractionCount = count - Int(offset / 4)
    }
    guard digits != 0 else { return (0, 0, 0) }

    let leadingZeros = digits.trailingZeroBitCount / 4
    digits &<<= UInt64((16 - count) * 4)
    let trailingZeros = digits.leadingZeroBitCount / 4
    digits &<<= UInt64(trailingZeros * 4)
    return (
      Self.integer(digits), trailingZeros - fractionCount, count - leadingZeros - trailingZeros
    )
  }

  /// The value of a number with at most 16 characters that is written as an integer.
  var shortInteger: Int64? {
    guard high == .max else { return nil }
    let (digits, count) = unsignedSymbols
    guard digits >> 3 & (digits >> 2 | digits >> 1) & 0x1111_1111_1111_1111 == 0 else { return nil }
    let magnitude = Int64(Self.integer(digits &<< UInt64((16 - count) * 4)))
    return first == Self.minus ? -magnitude : magnitude
  }

  /// The symbols after the sign, and how many there are. There must not be more than 16 characters.
  @inline(__always)
  private var unsignedSymbols: (symbols: UInt64, count: Int) {
    let count = 16 - (~low).leadingZeroBitCount / 4
    let symbols = low & .max >> UInt64((16 - count) * 4)
    return first == Self.minus ? (symbols >> 4, count - 1) : (symbols, count)
  }

  /// The value of 16 digits, of which the first is in the lowest bits.
  @inline(__always)
  private static func integer(_ digits: UInt64) -> UInt64 {
    // Combine neighbors into numbers of 2, 4, 8 and then 16 digits.
    var value = digits
    value = (value & 0x0F0F_0F0F_0F0F_0F0F) &* 10 &+ (value >> 4 & 0x0F0F_0F0F_0F0F_0F0F)
    value = (value & 0x00FF_00FF_00FF_00FF) &* 100 &+ (value >> 8 & 0x00FF_00FF_00FF_00FF)
    value = (value & 0x0000_FFFF_0000_FFFF) &* 10_000 &+ (value >> 16 & 0x0000_FFFF_0000_FFFF)
    return (value & 0xFFFF_FFFF) &* 100_000_000 &+ value >> 32
  }

  /// Removes and returns the first symbol, or `end` when there is none left.
  @inline(__always)
  mutating func next() -> UInt8 {
    let symbol = UInt8(truncatingIfNeeded: low & 0xF)
    low = low >> 4 | high << 60
    high = high >> 4 | 0xF << 60
    return symbol
  }

  /// Writes the number and returns its length. All `capacity` bytes at `start` must be writable.
  @inline(__always)
  func write(to start: UnsafeMutableRawPointer) -> Int {
    start.storeBytes(of: Self.unpack8(low).littleEndian, as: UInt64.self)
    if low >> 32 != 0xFFFF_FFFF {
      start.storeBytes(of: Self.unpack8(low >> 32).littleEndian, toByteOffset: 8, as: UInt64.self)
    }
    if high != .max {
      start.storeBytes(of: Self.unpack8(high).littleEndian, toByteOffset: 16, as: UInt64.self)
      start.storeBytes(of: Self.unpack8(high >> 32).littleEndian, toByteOffset: 24, as: UInt64.self)
    }
    return count
  }

  var text: String {
    withUnsafeTemporaryAllocation(byteCount: Self.capacity, alignment: 1) { buffer in
      let count = write(to: buffer.baseAddress.unsafelyUnwrapped)
      return String(decoding: buffer[..<count], as: UTF8.self)
    }
  }
}
