import Foundation

extension JSONValue {
  /// Options for ``JSONValue/serialized(options:)``.
  public struct SerializationOptions: Sendable, Hashable {
    public var prettyPrinted: Bool
    /// The string used to indent each pretty-printed level. Defaults to two
    /// spaces, matching `JSONEncoder`'s default.
    public var indent: String
    public init(
      prettyPrinted: Bool = false,
      indent: String = "  "
    ) {
      self.prettyPrinted = prettyPrinted
      self.indent = indent
    }

    public static let compact = SerializationOptions(prettyPrinted: false)
    public static let pretty = SerializationOptions(prettyPrinted: true)
  }

  /// Serializes this value to a JSON-encoded `String`.
  ///
  /// Object keys are emitted in their stored (insertion) order, so output is
  /// fully deterministic across processes — `JSONEncoder` does not preserve
  /// insertion order for keyed containers, so use this when you need
  /// reproducible bytes (snapshot tests, generated artifacts, signed
  /// payloads). See issue #149.
  ///
  /// Number tokens are emitted verbatim, including values outside the range
  /// of `Double` or `Decimal`. Non-finite Swift values cannot enter this tree.
  public func serialized(options: SerializationOptions = .compact) throws -> String {
    String(decoding: serializedBytes(options: options), as: UTF8.self)
  }

  /// UTF-8 encoded form of ``serialized(options:)``.
  public func serializedData(options: SerializationOptions = .compact) throws -> Data {
    Data(serializedBytes(options: options))
  }

  private func serializedBytes(options: SerializationOptions) -> [UInt8] {
    var writer = Writer(options: options)
    writer.write(self, level: 0)
    return writer.bytes
  }

  /// Appends UTF-8 directly instead of building a `String` piece by piece.
  private struct Writer {
    var bytes: [UInt8] = []
    let prettyPrinted: Bool
    let indent: [UInt8]

    init(options: SerializationOptions) {
      prettyPrinted = options.prettyPrinted
      indent = Array(options.indent.utf8)
      bytes.reserveCapacity(1024)
    }

    private mutating func append(_ literal: StaticString) {
      bytes.append(
        contentsOf: UnsafeBufferPointer(start: literal.utf8Start, count: literal.utf8CodeUnitCount)
      )
    }

    private mutating func appendNewlineAndIndent(level: Int) {
      bytes.append(0x0A)
      for _ in 0 ..< level {
        bytes.append(contentsOf: indent)
      }
    }

    mutating func write(_ value: JSONValue, level: Int) {
      switch value {
      case .null:
        append("null")
      case .boolean(let b):
        if b { append("true") } else { append("false") }
      case .numberLiteral(let number):
        bytes.append(contentsOf: number.rawValue.utf8)
      case .string(let s):
        appendQuoted(s)
      case .array(let array):
        if array.isEmpty {
          append("[]")
          return
        }
        bytes.append(0x5B)
        var first = true
        for element in array {
          if !first {
            bytes.append(0x2C)
          }
          first = false
          if prettyPrinted {
            appendNewlineAndIndent(level: level + 1)
          }
          write(element, level: level + 1)
        }
        if prettyPrinted {
          appendNewlineAndIndent(level: level)
        }
        bytes.append(0x5D)
      case .object(let dictionary):
        if dictionary.isEmpty {
          append("{}")
          return
        }
        bytes.append(0x7B)
        var first = true
        for (key, value) in dictionary {
          if !first {
            bytes.append(0x2C)
          }
          first = false
          if prettyPrinted {
            appendNewlineAndIndent(level: level + 1)
          }
          appendQuoted(key.rawValue)
          if prettyPrinted { append(" : ") } else { bytes.append(0x3A) }
          write(value, level: level + 1)
        }
        if prettyPrinted {
          appendNewlineAndIndent(level: level)
        }
        bytes.append(0x7D)
      }
    }

    private mutating func appendQuoted(_ string: String) {
      bytes.append(0x22)
      var string = string
      string.withUTF8 { utf8 in
        var runStart = 0
        for i in 0 ..< utf8.count {
          let b = utf8[i]
          guard b < 0x20 || b == 0x22 || b == 0x5C else { continue }
          bytes.append(contentsOf: UnsafeBufferPointer(rebasing: utf8[runStart ..< i]))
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
            bytes.append(digits.utf8Start[Int(b >> 4)])
            bytes.append(digits.utf8Start[Int(b & 0x0F)])
          }
        }
        bytes.append(contentsOf: UnsafeBufferPointer(rebasing: utf8[runStart...]))
      }
      bytes.append(0x22)
    }
  }
}
