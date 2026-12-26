/// Reads a string that is supposed to follow a grammar of ASCII characters.
struct CharacterReader {
  private let characters: UnsafeBufferPointer<UInt8>
  private var index = 0

  init(_ characters: UnsafeBufferPointer<UInt8>) { self.characters = characters }

  var isAtEnd: Bool { index == characters.count }
  var next: UInt8? { isAtEnd ? nil : characters[index] }

  mutating func skip(_ character: Unicode.Scalar) -> Bool {
    guard next == UInt8(ascii: character) else { return false }
    index += 1
    return true
  }

  /// Skips all characters that satisfy a condition and returns how many there were.
  private mutating func skip(while condition: (UInt8) -> Bool) -> Int {
    let start = index
    while let next, condition(next) { index += 1 }
    return index - start
  }

  mutating func skipDigits() -> Int { skip(while: \.isASCIIDigit) }
  mutating func skipHexDigits() -> Int { skip(while: \.isASCIIHexDigit) }

  /// Reads a number written with `count` digits.
  mutating func readNumber(digits count: Int) -> Int? {
    var number = 0
    for _ in 0 ..< count {
      guard let next, next.isASCIIDigit else { return nil }
      number = number * 10 + Int(next - UInt8(ascii: "0"))
      index += 1
    }
    return number
  }

  /// Skips four numbers up to 255 without leading zeros, separated by dots.
  mutating func skipIPv4Address() -> Bool {
    for position in 0 ..< 4 {
      guard position == 0 || skip(".") else { return false }
      let start = index
      let count = skipDigits()
      guard 1 ... 3 ~= count, count == 1 || characters[start] != UInt8(ascii: "0") else {
        return false
      }
      let number = characters[start ..< index].reduce(0) { $0 * 10 + Int($1 - UInt8(ascii: "0")) }
      guard number <= 255 else { return false }
    }
    return true
  }
}

extension String {
  /// Calls `body` with the UTF-8 code units. Those from 0x80 up are parts of non-ASCII characters.
  func withCharacters<Result>(_ body: (UnsafeBufferPointer<UInt8>) -> Result) -> Result {
    if let result = utf8.withContiguousStorageIfAvailable(body) { return result }
    var string = self
    return string.withUTF8(body)
  }

  /// Calls `body` with the characters unless some aren't ASCII.
  func withASCIICharacters<Result>(
    _ body: (UnsafeBufferPointer<UInt8>) -> Result
  ) -> Result? {
    withCharacters { characters in
      characters.allSatisfy { $0 < 0x80 } ? body(characters) : nil
    }
  }
}

extension UInt8 {
  var isASCIIDigit: Bool { UInt8(ascii: "0") ... UInt8(ascii: "9") ~= self }

  var isASCIILetter: Bool { UInt8(ascii: "a") ... UInt8(ascii: "z") ~= self | 0x20 }

  var isASCIIHexDigit: Bool {
    isASCIIDigit || UInt8(ascii: "a") ... UInt8(ascii: "f") ~= self | 0x20
  }

  var isASCIIWhitespace: Bool { 0x09 ... 0x0D ~= self || self == 0x20 }
}
