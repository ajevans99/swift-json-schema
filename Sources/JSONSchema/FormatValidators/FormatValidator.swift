import Foundation

public protocol FormatValidator: Sendable {
  /// The name of the format that this validator is responsible for.
  var formatName: String { get }
  /// Returns `true` if the provided string is valid for this format.
  func validate(_ value: String) -> Bool
}

public enum DefaultFormatValidators {
  /// Collection of the default validators provided by ``JSONSchema``.
  public static var all: [any FormatValidator] {
    [
      DateTimeFormatValidator(),
      DateFormatValidator(),
      TimeFormatValidator(),
      EmailFormatValidator(),
      HostnameFormatValidator(),
      IPv4FormatValidator(),
      IPv6FormatValidator(),
      UUIDFormatValidator(),
      URIFormatValidator(),
      URIReferenceFormatValidator(),
    ]
  }

  private static let types = all.map { ObjectIdentifier(type(of: $0)) }

  /// Whether a validator is one of these. They always give the same answer for a string, without
  /// any side effects.
  static func include(_ validator: any FormatValidator) -> Bool {
    // Finding this out with a cast takes many times as long.
    types.contains(ObjectIdentifier(type(of: validator)))
  }
}
