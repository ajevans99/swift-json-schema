import Foundation

/// A small utility for converting arbitrary Swift type names into valid JSON Schema anchor strings.
///
/// JSON Schema anchor names must match the regular expression `[A-Za-z_][A-Za-z0-9_\-\.]*`.
public enum SchemaAnchorName {
  private static let fallback = "_Anchor"

  public static func sanitized(_ rawValue: String) -> String {
    Self.sanitize(rawValue)
  }

  static func documentName(for type: Any.Type) -> String {
    // Private/local reflected names include an address that changes between processes.
    sanitized(
      String(reflecting: type)
        .replacingOccurrences(
          of: #"\(unknown context at \$[0-9a-fA-F]+\)\."#,
          with: "",
          options: .regularExpression
        )
    )
  }

  private static func sanitize(_ rawValue: String) -> String {
    let underscore = UInt8(ascii: "_")
    var characters: [UInt8] = []
    characters.reserveCapacity(rawValue.utf8.count + 1)
    for scalar in rawValue.unicodeScalars {
      let character = UInt8(exactly: scalar.value) ?? underscore
      switch character {
      case UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "0") ... UInt8(ascii: "9"):
        // Names can't start with these.
        if characters.isEmpty { characters.append(underscore) }
        characters.append(character)
      case UInt8(ascii: "A") ... UInt8(ascii: "Z"), UInt8(ascii: "a") ... UInt8(ascii: "z"):
        characters.append(character)
      default:
        characters.append(underscore)
      }
    }
    return characters.isEmpty ? fallback : String(decoding: characters, as: UTF8.self)
  }
}
