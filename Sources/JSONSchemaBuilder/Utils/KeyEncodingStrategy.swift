/// A protocol that defines how string keys should be encoded.
///
/// Implementations of this protocol provide different strategies for transforming
/// string keys, such as converting between different case styles.
public protocol KeyEncodingStrategy {
  static func encode(_ key: String) -> String
}

/// A collection of key encoding strategies that can be used to transform string keys.
///
/// This type provides static access to various key encoding strategies and allows
/// for custom strategy implementations.
public struct KeyEncodingStrategies {
  private let strategy: any KeyEncodingStrategy.Type

  private init(_ strategy: any KeyEncodingStrategy.Type) {
    self.strategy = strategy
  }

  /// Returns a strategy that performs no transformation on the input key.
  ///
  /// Example:
  /// ```swift
  /// let strategy = KeyEncodingStrategies.identity
  /// strategy.encode("helloWorld") // "helloWorld"
  /// strategy.encode("userID") // "userID"
  /// strategy.encode("JSONSchema") // "JSONSchema"
  /// ```
  public static var identity: Self { Self(Identity.self) }

  /// Returns a strategy that converts camelCase to snake_case.
  ///
  /// Example:
  /// ```swift
  /// let strategy = KeyEncodingStrategies.snakeCase
  /// strategy.encode("helloWorld") // "hello_world"
  /// strategy.encode("userID") // "user_id"
  /// strategy.encode("JSONSchema") // "json_schema"
  /// strategy.encode("URLRequest") // "url_request"
  /// ```
  public static var snakeCase: Self { Self(SnakeCase.self) }

  /// Returns a strategy that converts to kebab-case.
  ///
  /// This strategy converts camelCase to kebab-case.
  ///
  /// Example:
  /// ```swift
  /// let strategy = KeyEncodingStrategies.kebabCase
  /// strategy.encode("helloWorld") // "hello-world"
  /// strategy.encode("userID") // "user-id"
  /// strategy.encode("JSONSchema") // "json-schema"
  /// strategy.encode("URLRequest") // "url-request"
  /// ```
  public static var kebabCase: Self { Self(KebabCase.self) }

  /// Returns a custom encoding strategy.
  ///
  /// Example:
  /// ```swift
  /// struct UppercaseStrategy: KeyEncodingStrategy {
  ///   static func encode(_ key: String) -> String {
  ///     key.uppercased()
  ///   }
  /// }
  ///
  /// let strategy = KeyEncodingStrategies.custom(UppercaseStrategy.self)
  /// strategy.encode("helloWorld") // "HELLOWORLD"
  /// strategy.encode("userID") // "USERID"
  /// strategy.encode("JSONSchema") // "JSONSCHEMA"
  /// ```
  /// - Parameter type: A type conforming to `KeyEncodingStrategy` that provides
  ///   custom key encoding behavior.
  /// - Returns: A new `KeyEncodingStrategies` instance using the provided strategy type.
  public static func custom(_ type: any KeyEncodingStrategy.Type) -> Self { Self(type) }

  /// Encodes the given key using the current strategy.
  ///
  /// - Parameter key: The string key to encode.
  /// - Returns: The encoded string key.
  public func encode(_ key: String) -> String {
    strategy.encode(key)
  }

  /// A strategy that performs no transformation on the input key.
  ///
  /// This strategy simply returns the input key unchanged.
  public struct Identity: KeyEncodingStrategy {
    public static func encode(_ key: String) -> String { key }
  }

  /// A strategy that converts camelCase to snake_case.
  ///
  /// This strategy:
  /// - Converts uppercase letters to lowercase
  /// - Inserts underscores before uppercase letters (except at the start)
  /// - Preserves existing underscores
  /// - Handles acronyms by treating consecutive uppercase letters as a single word
  ///
  /// Examples:
  /// ```swift
  /// strategy.encode("helloWorld") // "hello_world"
  /// strategy.encode("userID") // "user_id"
  /// strategy.encode("JSONSchema") // "json_schema"
  /// strategy.encode("URLRequest") // "url_request"
  /// ```
  public struct SnakeCase: KeyEncodingStrategy {
    public static func encode(_ key: String) -> String {
      key.separatingWords(with: "_")
    }
  }

  /// A strategy that converts to kebab-case.
  ///
  /// This strategy:
  /// - Converts uppercase letters to lowercase
  /// - Inserts hyphens before uppercase letters (except at the start)
  /// - Converts existing underscores to hyphens
  /// - Preserves existing hyphens
  /// - Handles acronyms by treating consecutive uppercase letters as a single word
  ///
  /// Examples:
  /// ```swift
  /// strategy.encode("helloWorld") // "hello-world"
  /// strategy.encode("userID") // "user-id"
  /// strategy.encode("JSONSchema") // "json-schema"
  /// strategy.encode("URLRequest") // "url-request"
  /// ```
  public struct KebabCase: KeyEncodingStrategy {
    public static func encode(_ key: String) -> String {
      key.separatingWords(with: "-")
    }
  }
}

extension String {
  /// Writes a camel-case key in lowercase, with a separator between its words instead of any
  /// underscores.
  fileprivate func separatingWords(with separator: Unicode.Scalar) -> String {
    var key = self
    if let result = key.withUTF8({ Self.separatingWords(ofASCII: $0, with: separator) }) {
      return result
    }

    var result = ""
    var previousWasUppercase = false
    var rest = Substring(self)
    while let character = rest.popFirst() {
      guard character.isUppercase else {
        result.append(character == "_" ? Character(separator) : character)
        previousWasUppercase = false
        continue
      }
      // An acronym is one word, but its last letter can belong to the next one.
      if !result.isEmpty, !previousWasUppercase || rest.first?.isUppercase == false {
        result.append(Character(separator))
      }
      result.append(character.lowercased())
      previousWasUppercase = true
    }
    return result
  }

  /// Does the same for the UTF-8 of a key, or returns `nil` if it isn't only ASCII.
  private static func separatingWords(
    ofASCII key: UnsafeBufferPointer<UInt8>,
    with separator: Unicode.Scalar
  ) -> String? {
    guard key.allSatisfy({ $0 < 0x80 }) else { return nil }
    let separator = UInt8(ascii: separator)
    let uppercase = UInt8(ascii: "A") ... UInt8(ascii: "Z")
    return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: key.count * 2) { result in
      var count = 0
      func append(_ character: UInt8) {
        result.initializeElement(at: count, to: character)
        count += 1
      }
      for (index, character) in key.enumerated() {
        guard uppercase ~= character else {
          append(character == UInt8(ascii: "_") ? separator : character)
          continue
        }
        if index > 0,
          !(uppercase ~= key[index - 1])
            || index + 1 < key.count && !(uppercase ~= key[index + 1])
        {
          append(separator)
        }
        append(character | 0x20)
      }
      return String(decoding: UnsafeBufferPointer(rebasing: result[..<count]), as: UTF8.self)
    }
  }
}
