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
    withSerializedBytes(options: options) { String(decoding: $0, as: UTF8.self) }
  }

  /// UTF-8 encoded form of ``serialized(options:)``.
  public func serializedData(options: SerializationOptions = .compact) throws -> Data {
    withSerializedBytes(options: options) { Data($0) }
  }

  @inline(__always)
  private func withSerializedBytes<Result>(
    options: SerializationOptions,
    _ body: (UnsafeRawBufferPointer) -> Result
  ) -> Result {
    var serializer = Serializer(options: options)
    serializer.write(self, level: 0)
    return body(serializer.output.bytes)
  }

  /// Appends UTF-8 directly instead of building a `String` piece by piece.
  private struct Serializer: ~Copyable {
    var output = ByteWriter(capacity: 1024)
    let prettyPrinted: Bool
    let indent: [UInt8]

    init(options: SerializationOptions) {
      prettyPrinted = options.prettyPrinted
      indent = options.prettyPrinted ? Array(options.indent.utf8) : []
    }

    private mutating func appendNewlineAndIndent(level: Int) {
      output.append(0x0A)
      for _ in 0 ..< level {
        indent.withUnsafeBytes { output.append($0) }
      }
    }

    @inline(__always)
    mutating func write(_ value: JSONValue, level: Int) {
      switch value {
      case .null:
        output.append("null")
      case .boolean(let b):
        if b { output.append("true") } else { output.append("false") }
      case .numberLiteral(let number):
        output.append(number.token)
      case .string(let s):
        output.appendQuoted(s)
      case .array, .object:
        writeContainer(value, level: level)
      }
    }

    private mutating func writeContainer(_ value: JSONValue, level: Int) {
      switch value {
      case .array(let array):
        if array.isEmpty {
          output.append("[]")
          return
        }
        output.append(0x5B)
        var first = true
        for element in array {
          if !first {
            output.append(0x2C)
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
        output.append(0x5D)
      case .object(let dictionary):
        if dictionary.isEmpty {
          output.append("{}")
          return
        }
        output.append(0x7B)
        var first = true
        for (key, value) in dictionary {
          if !first {
            output.append(0x2C)
          }
          first = false
          if prettyPrinted {
            appendNewlineAndIndent(level: level + 1)
          }
          output.appendQuoted(key.rawValue)
          if prettyPrinted { output.append(" : ") } else { output.append(0x3A) }
          write(value, level: level + 1)
        }
        if prettyPrinted {
          appendNewlineAndIndent(level: level)
        }
        output.append(0x7D)
      default:
        break
      }
    }
  }
}
