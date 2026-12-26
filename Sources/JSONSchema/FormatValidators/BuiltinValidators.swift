import Foundation

// MARK: - Date and Time

/// Validates RFC 3339 syntax and calendar dates, with optional fractional seconds.
///
/// Leap seconds must fall at UTC month-end 23:59, after applying the offset.
/// Historical leap-second announcements are not checked.
public struct DateTimeFormatValidator: FormatValidator {
  public let formatName = "date-time"

  public func validate(_ value: String) -> Bool {
    value.withCharacters { characters in
      var reader = CharacterReader(characters)
      guard let date = reader.readDate(), reader.skip("T") || reader.skip("t"),
        let time = reader.readTime(), reader.isAtEnd
      else { return false }
      guard time.isLeapSecond else { return true }
      // An offset under 24 hours can put UTC 23:59 on this date or the previous date.
      if time.utcMinutes == -1 { return date.day == 1 }
      return time.utcMinutes == 23 * 60 + 59 && date.day == date.monthLength
    }
  }
}

/// Validates a zero-padded RFC 3339 full-date, including calendar boundaries.
public struct DateFormatValidator: FormatValidator {
  public let formatName = "date"

  public func validate(_ value: String) -> Bool {
    value.withCharacters { characters in
      var reader = CharacterReader(characters)
      return reader.readDate() != nil && reader.isAtEnd
    }
  }
}

/// Validates RFC 3339 full-time with a required UTC marker or numeric offset.
///
/// Leap seconds must correspond to UTC 23:59; historical announcements are not checked.
public struct TimeFormatValidator: FormatValidator {
  public let formatName = "time"

  public func validate(_ value: String) -> Bool {
    value.withCharacters { characters in
      var reader = CharacterReader(characters)
      guard let time = reader.readTime(), reader.isAtEnd else { return false }
      return !time.isLeapSecond || time.utcMinutes == -1 || time.utcMinutes == 23 * 60 + 59
    }
  }
}

extension CharacterReader {
  /// Reads a full-date that exists.
  fileprivate mutating func readDate() -> (day: Int, monthLength: Int)? {
    guard let year = readNumber(digits: 4), skip("-"),
      let month = readNumber(digits: 2), 1 ... 12 ~= month, skip("-"),
      let day = readNumber(digits: 2)
    else { return nil }
    let monthLength =
      switch month {
      case 2:
        year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400)) ? 29 : 28
      case 4, 6, 9, 11: 30
      default: 31
      }
    return 1 ... monthLength ~= day ? (day, monthLength) : nil
  }

  /// Reads a full-time. The minutes since midnight in UTC can be those of another day.
  fileprivate mutating func readTime() -> (utcMinutes: Int, isLeapSecond: Bool)? {
    guard let minutes = readHoursAndMinutes(), skip(":"),
      let second = readNumber(digits: 2), second <= 60
    else { return nil }
    if skip(".") {
      guard skipDigits() > 0 else { return nil }
    }

    if skip("Z") || skip("z") { return (minutes, second == 60) }
    let isBehind = skip("-")
    guard isBehind || skip("+"), let offset = readHoursAndMinutes() else { return nil }
    return (isBehind ? minutes + offset : minutes - offset, second == 60)
  }

  private mutating func readHoursAndMinutes() -> Int? {
    guard let hour = readNumber(digits: 2), hour < 24, skip(":"),
      let minute = readNumber(digits: 2), minute < 60
    else { return nil }
    return hour * 60 + minute
  }
}

// MARK: - Network/IDs

public struct EmailFormatValidator: FormatValidator {
  public let formatName = "email"
  nonisolated(unsafe) private static let regex = try! Regex(#"^[^@\s]+@[^@\s]+\.[^@\s]+$"#)

  public func validate(_ value: String) -> Bool {
    value.withASCIICharacters { characters in
      guard let separator = characters.firstIndex(of: UInt8(ascii: "@")), separator > 0,
        !characters.contains(where: \.isASCIIWhitespace)
      else { return false }
      let domain = characters[(separator + 1)...]
      return !domain.contains(UInt8(ascii: "@"))
        && domain.dropFirst().dropLast().contains(UInt8(ascii: "."))
    } ?? (value.firstMatch(of: Self.regex) != nil)
  }
}

public struct HostnameFormatValidator: FormatValidator {
  public let formatName = "hostname"
  nonisolated(unsafe) private static let regex = try! Regex(
    #"^(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)(?:\.(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?))*$"#
  )

  public func validate(_ value: String) -> Bool {
    value.withASCIICharacters { characters in
      var rest = characters[...]
      while true {
        let label = rest.prefix {
          $0.isASCIILetter || $0.isASCIIDigit || $0 == UInt8(ascii: "-")
        }
        guard 1 ... 63 ~= label.count, label.first != UInt8(ascii: "-"),
          label.last != UInt8(ascii: "-")
        else { return false }
        rest = rest[label.endIndex...]
        guard let separator = rest.popFirst() else { return true }
        guard separator == UInt8(ascii: ".") else { return false }
      }
    } ?? (value.firstMatch(of: Self.regex) != nil)
  }
}

public struct IPv4FormatValidator: FormatValidator {
  public let formatName = "ipv4"
  nonisolated(unsafe) private static let regex = try! Regex(
    #"^(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}$"#
  )

  public func validate(_ value: String) -> Bool {
    value.withASCIICharacters { characters in
      var reader = CharacterReader(characters)
      return reader.skipIPv4Address() && reader.isAtEnd
    } ?? (value.firstMatch(of: Self.regex) != nil)
  }
}

public struct IPv6FormatValidator: FormatValidator {
  public let formatName = "ipv6"

  public func validate(_ value: String) -> Bool { value.withCharacters(Self.validate) }

  fileprivate static func validate(_ value: UnsafeBufferPointer<UInt8>) -> Bool {
    let colon = UInt8(ascii: ":")
    var reader = CharacterReader(value)
    var groupCount = 0
    var isCompressed = false
    // An address can only begin or end with a colon as part of "::".
    if reader.skip(":") {
      guard reader.next == colon else { return false }
    } else if reader.isAtEnd {
      return false
    }
    while !reader.isAtEnd {
      if reader.skip(":") {
        // This is the second colon in a row.
        guard !isCompressed else { return false }
        isCompressed = true
        if reader.isAtEnd { break }
      }

      var address = reader
      if address.skipIPv4Address(), address.isAtEnd {
        groupCount += 2
        break
      }
      guard 1 ... 4 ~= reader.skipHexDigits() else { return false }
      groupCount += 1
      if reader.isAtEnd { break }
      guard reader.skip(":"), !reader.isAtEnd else { return false }
    }
    // Compression must replace at least one of the eight 16-bit groups.
    return isCompressed ? groupCount < 8 : groupCount == 8
  }
}

public struct UUIDFormatValidator: FormatValidator {
  public let formatName = "uuid"

  public func validate(_ value: String) -> Bool {
    guard value.utf8.count == 36 else { return UUID(uuidString: value) != nil }
    return value.withCharacters { characters in
      characters.indices.allSatisfy { index in
        switch index {
        case 8, 13, 18, 23: characters[index] == UInt8(ascii: "-")
        default: characters[index].isASCIIHexDigit
        }
      }
    }
  }
}

public struct URIFormatValidator: FormatValidator {
  public let formatName = "uri"

  public func validate(_ value: String) -> Bool {
    value.withCharacters { Self.validateReference($0, requiresScheme: true) }
  }

  fileprivate typealias Characters = Slice<UnsafeBufferPointer<UInt8>>

  fileprivate static func validateReference(
    _ value: UnsafeBufferPointer<UInt8>,
    requiresScheme: Bool
  ) -> Bool {
    var rest = value[...]
    let prefix = rest.prefix {
      $0 != UInt8(ascii: "/") && $0 != UInt8(ascii: "?") && $0 != UInt8(ascii: "#")
    }
    if let colon = prefix.firstIndex(of: UInt8(ascii: ":")) {
      let scheme = prefix[..<colon]
      guard scheme.first?.isASCIILetter == true, scheme.allSatisfy(isSchemeCharacter) else {
        return false
      }
      rest = rest[(colon + 1)...]
    } else if requiresScheme {
      return false
    }

    if let marker = rest.firstIndex(of: UInt8(ascii: "#")) {
      guard isValidComponent(rest[(marker + 1)...], allows: isQueryCharacter) else { return false }
      rest = rest[..<marker]
    }
    if let marker = rest.firstIndex(of: UInt8(ascii: "?")) {
      guard isValidComponent(rest[(marker + 1)...], allows: isQueryCharacter) else { return false }
      rest = rest[..<marker]
    }

    if rest.starts(with: "//".utf8) {
      let authorityAndPath = rest.dropFirst(2)
      let pathStart = authorityAndPath.firstIndex(of: UInt8(ascii: "/")) ?? rest.endIndex
      guard isValidAuthority(authorityAndPath[..<pathStart]) else { return false }
      rest = authorityAndPath[pathStart...]
    }
    return isValidComponent(rest) { isPathCharacter($0) || $0 == UInt8(ascii: "/") }
  }

  private static func isValidAuthority(_ authority: Characters) -> Bool {
    var hostAndPort = authority
    if let separator = authority.firstIndex(of: UInt8(ascii: "@")) {
      hostAndPort = authority[(separator + 1)...]
      guard !hostAndPort.contains(UInt8(ascii: "@")),
        isValidComponent(
          authority[..<separator],
          allows: { isUnreserved($0) || isSubDelimiter($0) || $0 == UInt8(ascii: ":") }
        )
      else { return false }
    }

    let port: Characters
    if hostAndPort.first == UInt8(ascii: "[") {
      guard let closingBracket = hostAndPort.firstIndex(of: UInt8(ascii: "]")),
        isValidIPLiteral(hostAndPort[..<closingBracket].dropFirst())
      else { return false }
      port = hostAndPort[(closingBracket + 1)...]
      guard port.isEmpty || port.first == UInt8(ascii: ":") else { return false }
    } else {
      let host = hostAndPort.prefix { $0 != UInt8(ascii: ":") }
      port = hostAndPort[host.endIndex...]
      guard isValidComponent(host, allows: { isUnreserved($0) || isSubDelimiter($0) }) else {
        return false
      }
    }
    return port.dropFirst().allSatisfy(\.isASCIIDigit)
  }

  private static func isValidIPLiteral(_ literal: Characters) -> Bool {
    if IPv6FormatValidator.validate(UnsafeBufferPointer(rebasing: literal)) { return true }

    guard literal.first == UInt8(ascii: "v") || literal.first == UInt8(ascii: "V"),
      let dot = literal.firstIndex(of: UInt8(ascii: "."))
    else { return false }
    let version = literal[..<dot].dropFirst()
    let address = literal[(dot + 1)...]
    return !version.isEmpty && version.allSatisfy(\.isASCIIHexDigit) && !address.isEmpty
      && address.allSatisfy {
        isUnreserved($0) || isSubDelimiter($0) || $0 == UInt8(ascii: ":")
      }
  }

  /// Whether every character is allowed or part of a percent encoding.
  private static func isValidComponent(
    _ component: Characters,
    allows isAllowed: (UInt8) -> Bool
  ) -> Bool {
    var rest = component
    while let character = rest.popFirst() {
      if character == UInt8(ascii: "%") {
        guard rest.popFirst()?.isASCIIHexDigit == true, rest.popFirst()?.isASCIIHexDigit == true
        else { return false }
      } else if !isAllowed(character) {
        return false
      }
    }
    return true
  }

  private static func isQueryCharacter(_ character: UInt8) -> Bool {
    isPathCharacter(character) || character == UInt8(ascii: "/") || character == UInt8(ascii: "?")
  }

  private static func isPathCharacter(_ character: UInt8) -> Bool {
    isUnreserved(character) || isSubDelimiter(character) || character == UInt8(ascii: ":")
      || character == UInt8(ascii: "@")
  }

  private static func isUnreserved(_ character: UInt8) -> Bool {
    if character.isASCIILetter || character.isASCIIDigit { return true }
    switch character {
    case UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "~"): return true
    default: return false
    }
  }

  private static func isSubDelimiter(_ character: UInt8) -> Bool {
    switch character {
    case UInt8(ascii: "!"), UInt8(ascii: "$"), UInt8(ascii: "&"), UInt8(ascii: "'"),
      UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "*"), UInt8(ascii: "+"),
      UInt8(ascii: ","), UInt8(ascii: ";"), UInt8(ascii: "="):
      true
    default: false
    }
  }

  private static func isSchemeCharacter(_ character: UInt8) -> Bool {
    character.isASCIILetter || character.isASCIIDigit || character == UInt8(ascii: "+")
      || character == UInt8(ascii: "-") || character == UInt8(ascii: ".")
  }
}

/// Validates raw URI-reference syntax without repairing or percent-encoding the input.
public struct URIReferenceFormatValidator: FormatValidator {
  public let formatName = "uri-reference"

  public func validate(_ value: String) -> Bool {
    value.withCharacters { URIFormatValidator.validateReference($0, requiresScheme: false) }
  }
}

// MARK: - Purity

extension DateTimeFormatValidator: PureFormatValidator {}
extension DateFormatValidator: PureFormatValidator {}
extension TimeFormatValidator: PureFormatValidator {}
extension EmailFormatValidator: PureFormatValidator {}
extension HostnameFormatValidator: PureFormatValidator {}
extension IPv4FormatValidator: PureFormatValidator {}
extension IPv6FormatValidator: PureFormatValidator {}
extension UUIDFormatValidator: PureFormatValidator {}
extension URIFormatValidator: PureFormatValidator {}
extension URIReferenceFormatValidator: PureFormatValidator {}
