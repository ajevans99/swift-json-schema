import Foundation

// MARK: - Date and Time

/// Validates RFC 3339 syntax and calendar dates, with optional fractional seconds.
/// Leap seconds must fall at UTC month-end 23:59, after applying the offset.
/// Historical leap-second announcements are not checked.
public struct DateTimeFormatValidator: FormatValidator {
  public let formatName = "date-time"

  public func validate(_ value: String) -> Bool {
    var reader = RFC3339Reader(value)
    guard let date = reader.readDate(), reader.consume(0x54) || reader.consume(0x74),
      let time = reader.readTime(), reader.isAtEnd
    else { return false }
    guard time.leapSecond else { return true }
    return time.utcMinutes == -1
      ? date.day == 1
      : time.utcMinutes == 23 * 60 + 59 && date.day == date.monthLength
  }
}

/// Validates a zero-padded RFC 3339 full-date, including calendar boundaries.
public struct DateFormatValidator: FormatValidator {
  public let formatName = "date"

  public func validate(_ value: String) -> Bool {
    var reader = RFC3339Reader(value)
    return reader.readDate() != nil && reader.isAtEnd
  }
}

/// Validates RFC 3339 full-time with a required UTC marker or numeric offset.
/// Leap seconds must correspond to UTC 23:59; historical announcements are not checked.
public struct TimeFormatValidator: FormatValidator {
  public let formatName = "time"

  public func validate(_ value: String) -> Bool {
    var reader = RFC3339Reader(value)
    guard let time = reader.readTime(), reader.isAtEnd else { return false }
    return !time.leapSecond || time.utcMinutes == -1 || time.utcMinutes == 23 * 60 + 59
  }
}

/// Owns an ordinary Swift UTF-8 iterator. Parsing does not require shared
/// regular expressions, retaining a buffer pointer, or allocating substrings.
private struct RFC3339Reader {
  private var iterator: String.UTF8View.Iterator
  private var next: UInt8?

  init(_ value: String) {
    var iterator = value.utf8.makeIterator()
    self.next = iterator.next()
    self.iterator = iterator
  }

  var isAtEnd: Bool { next == nil }

  mutating func consume(_ byte: UInt8) -> Bool {
    guard next == byte else { return false }
    next = iterator.next()
    return true
  }

  private mutating func number(digits: Int) -> Int? {
    var result = 0
    for _ in 0 ..< digits {
      guard let digit = next, (0x30 ... 0x39).contains(digit) else { return nil }
      result = result * 10 + Int(digit - 0x30)
      next = iterator.next()
    }
    return result
  }

  mutating func readDate() -> (day: Int, monthLength: Int)? {
    guard let year = number(digits: 4), consume(0x2D),
      let month = number(digits: 2), (1 ... 12).contains(month), consume(0x2D),
      let day = number(digits: 2)
    else { return nil }
    let monthLength: Int =
      switch month {
      case 2:
        year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
          ? 29 : 28
      case 4, 6, 9, 11: 30
      default: 31
      }
    guard (1 ... monthLength).contains(day) else { return nil }
    return (day, monthLength)
  }

  private mutating func hoursAndMinutes() -> Int? {
    guard let hour = number(digits: 2), hour < 24, consume(0x3A),
      let minute = number(digits: 2), minute < 60
    else { return nil }
    return hour * 60 + minute
  }

  mutating func readTime() -> (utcMinutes: Int, leapSecond: Bool)? {
    guard let minutes = hoursAndMinutes(), consume(0x3A),
      let second = number(digits: 2), second <= 60
    else { return nil }
    if consume(0x2E) {
      guard let digit = next, (0x30 ... 0x39).contains(digit) else { return nil }
      while let digit = next, (0x30 ... 0x39).contains(digit) {
        next = iterator.next()
      }
    }
    if consume(0x5A) || consume(0x7A) { return (minutes, second == 60) }
    let negative = consume(0x2D)
    guard negative || consume(0x2B), let offset = hoursAndMinutes() else { return nil }
    return (negative ? minutes + offset : minutes - offset, second == 60)
  }
}

// MARK: - Network/IDs

public struct EmailFormatValidator: FormatValidator {
  public let formatName = "email"

  public func validate(_ value: String) -> Bool {
    // Preserve the existing permissive shape: nonempty local part, one @,
    // and a dot with a character on either side in the domain. This is not
    // an RFC 5322 parser. Iterate graphemes like the previous Swift Regex.
    var hasLocalPart = false
    var sawAt = false
    var hasDomainPrefix = false
    var sawInnerDot = false
    var hasDomainSuffix = false
    for character in value {
      guard !character.isWhitespace else { return false }
      if character == "@" {
        guard hasLocalPart, !sawAt else { return false }
        sawAt = true
      } else if sawAt {
        if sawInnerDot { hasDomainSuffix = true }
        if character == ".", hasDomainPrefix { sawInnerDot = true }
        hasDomainPrefix = true
      } else {
        hasLocalPart = true
      }
    }
    return sawAt && hasDomainSuffix
  }
}

public struct HostnameFormatValidator: FormatValidator {
  public let formatName = "hostname"

  public func validate(_ value: String) -> Bool {
    var labelLength = 0
    var endsInHyphen = false
    for byte in value.utf8 {
      switch byte {
      case 48 ... 57, 65 ... 90, 97 ... 122:
        labelLength += 1
        endsInHyphen = false
      case 45:
        guard labelLength > 0 else { return false }
        labelLength += 1
        endsInHyphen = true
      case 46:
        guard labelLength > 0, !endsInHyphen else { return false }
        labelLength = 0
      default:
        return false
      }
      guard labelLength <= 63 else { return false }
    }
    return labelLength > 0 && !endsInHyphen
  }
}

public struct IPv4FormatValidator: FormatValidator {
  public let formatName = "ipv4"

  public func validate(_ value: String) -> Bool { Self.isValidAddress(value[...]) }

  // The RFC 3986 dec-octet grammar is ASCII only. Reuse this implementation
  // for both a standalone IPv4 address and an IPv6 dotted-decimal tail.
  fileprivate static func isValidAddress(_ value: Substring) -> Bool {
    let octets = value.split(separator: ".", omittingEmptySubsequences: false)
    return octets.count == 4
      && octets.allSatisfy { octet in
        guard
          (1 ... 3).contains(octet.utf8.count),
          octet.utf8.allSatisfy({ (48 ... 57).contains($0) }),
          octet.utf8.count == 1 || octet.first != "0",
          let number = Int(octet),
          number <= 255
        else { return false }
        return true
      }
  }
}

public struct IPv6FormatValidator: FormatValidator {
  public let formatName = "ipv6"

  public func validate(_ value: String) -> Bool {
    // Six hextets followed by a dotted-decimal IPv4 tail is the longest form.
    guard value.utf8.count <= 45 else { return false }

    let sections = value.split(separator: "::", omittingEmptySubsequences: false)
    guard sections.count <= 2 else { return false }

    var hextetCount = 0
    for (sectionIndex, section) in sections.enumerated() where !section.isEmpty {
      let groups = section.split(separator: ":", omittingEmptySubsequences: false)
      for (groupIndex, group) in groups.enumerated() {
        if group.contains(".") {
          guard
            sectionIndex == sections.count - 1,
            groupIndex == groups.count - 1,
            IPv4FormatValidator.isValidAddress(group)
          else { return false }
          hextetCount += 2
        } else {
          guard
            (1 ... 4).contains(group.utf8.count),
            group.utf8.allSatisfy({
              (48 ... 57).contains($0) || (65 ... 70).contains($0) || (97 ... 102).contains($0)
            })
          else { return false }
          hextetCount += 1
        }
      }
    }

    // Compression must replace at least one of the eight 16-bit groups.
    return sections.count == 2 ? hextetCount < 8 : hextetCount == 8
  }
}

public struct UUIDFormatValidator: FormatValidator {
  public let formatName = "uuid"
  public func validate(_ value: String) -> Bool { UUID(uuidString: value) != nil }
}

public struct URIFormatValidator: FormatValidator {
  public let formatName = "uri"
  public func validate(_ value: String) -> Bool {
    Self.validateReference(value, requiresScheme: true)
  }

  fileprivate static func validateReference(_ value: String, requiresScheme: Bool) -> Bool {
    let bytes = Array(value.utf8)
    let prefixEnd = bytes.firstIndex { $0 == 47 || $0 == 63 || $0 == 35 } ?? bytes.endIndex
    var hierarchy: [UInt8]
    if let colon = bytes[..<prefixEnd].firstIndex(of: 58) {
      guard colon > 0, Self.isAlpha(bytes[0]),
        bytes[1 ..< colon].allSatisfy(Self.isSchemeCharacter)
      else { return false }
      hierarchy = Array(bytes[(colon + 1)...])
    } else {
      guard !requiresScheme else { return false }
      hierarchy = bytes
    }

    if let fragmentMarker = hierarchy.firstIndex(of: 35) {
      let fragment = Array(hierarchy[(fragmentMarker + 1)...])
      guard
        !fragment.contains(35),
        Self.isValidComponent(
          fragment,
          allows: {
            Self.isPChar($0) || $0 == 47 || $0 == 63
          }
        )
      else { return false }
      hierarchy = Array(hierarchy[..<fragmentMarker])
    }

    if let queryMarker = hierarchy.firstIndex(of: 63) {
      let query = Array(hierarchy[(queryMarker + 1)...])
      guard Self.isValidComponent(query, allows: { Self.isPChar($0) || $0 == 47 || $0 == 63 })
      else { return false }
      hierarchy = Array(hierarchy[..<queryMarker])
    }

    guard hierarchy.starts(with: [47, 47]) else {
      return Self.isValidComponent(hierarchy, allows: { Self.isPChar($0) || $0 == 47 })
    }

    let authorityAndPath = Array(hierarchy.dropFirst(2))
    let pathStart = authorityAndPath.firstIndex(of: 47) ?? authorityAndPath.endIndex
    let authority = Array(authorityAndPath[..<pathStart])
    let path = Array(authorityAndPath[pathStart...])
    return Self.isValidAuthority(authority)
      && Self.isValidComponent(path, allows: { Self.isPChar($0) || $0 == 47 })
  }

  private static func isValidAuthority(_ bytes: [UInt8]) -> Bool {
    let atSigns = bytes.indices.filter { bytes[$0] == 64 }
    guard atSigns.count <= 1 else { return false }

    var hostPort = bytes
    if let atSign = atSigns.first {
      let userInfo = Array(bytes[..<atSign])
      guard
        isValidComponent(
          userInfo,
          allows: {
            isUnreserved($0) || isSubDelimiter($0) || $0 == 58
          }
        )
      else { return false }
      hostPort = Array(bytes[(atSign + 1)...])
    }

    if hostPort.first == 91 {
      guard
        let closingBracket = hostPort.firstIndex(of: 93),
        isValidIPLiteral(Array(hostPort[1 ..< closingBracket]))
      else { return false }
      let port = Array(hostPort[(closingBracket + 1)...])
      return port.isEmpty || (port[0] == 58 && port.dropFirst().allSatisfy(isDigit))
    }

    guard !hostPort.contains(91), !hostPort.contains(93) else { return false }
    let colons = hostPort.indices.filter { hostPort[$0] == 58 }
    guard colons.count <= 1 else { return false }
    let host = colons.first.map { Array(hostPort[..<$0]) } ?? hostPort
    guard
      isValidComponent(host, allows: { isUnreserved($0) || isSubDelimiter($0) })
    else { return false }
    guard let colon = colons.first else { return true }
    return hostPort[(colon + 1)...].allSatisfy(isDigit)
  }

  private static func isValidIPLiteral(_ bytes: [UInt8]) -> Bool {
    let value = String(decoding: bytes, as: UTF8.self)
    if IPv6FormatValidator().validate(value) {
      return true
    }

    guard
      bytes.count > 3,
      bytes[0] == 118 || bytes[0] == 86,
      let dot = bytes.firstIndex(of: 46),
      dot > 1,
      dot < bytes.count - 1,
      bytes[1 ..< dot].allSatisfy(isHexDigit)
    else { return false }
    return bytes[(dot + 1)...]
      .allSatisfy {
        isUnreserved($0) || isSubDelimiter($0) || $0 == 58
      }
  }

  private static func isValidComponent(
    _ bytes: [UInt8],
    allows allowed: (UInt8) -> Bool
  ) -> Bool {
    var index = 0
    while index < bytes.count {
      if bytes[index] == 37 {
        guard
          index + 2 < bytes.count,
          isHexDigit(bytes[index + 1]),
          isHexDigit(bytes[index + 2])
        else { return false }
        index += 3
      } else {
        guard allowed(bytes[index]) else { return false }
        index += 1
      }
    }
    return true
  }

  private static func isPChar(_ byte: UInt8) -> Bool {
    isUnreserved(byte) || isSubDelimiter(byte) || byte == 58 || byte == 64
  }

  private static func isUnreserved(_ byte: UInt8) -> Bool {
    isAlpha(byte) || isDigit(byte) || byte == 45 || byte == 46 || byte == 95 || byte == 126
  }

  private static func isSubDelimiter(_ byte: UInt8) -> Bool {
    switch byte {
    case 33, 36, 38, 39, 40, 41, 42, 43, 44, 59, 61: true
    default: false
    }
  }

  private static func isSchemeCharacter(_ byte: UInt8) -> Bool {
    isAlpha(byte) || isDigit(byte) || byte == 43 || byte == 45 || byte == 46
  }

  private static func isAlpha(_ byte: UInt8) -> Bool {
    (65 ... 90).contains(byte) || (97 ... 122).contains(byte)
  }

  private static func isDigit(_ byte: UInt8) -> Bool {
    (48 ... 57).contains(byte)
  }

  private static func isHexDigit(_ byte: UInt8) -> Bool {
    isDigit(byte) || (65 ... 70).contains(byte) || (97 ... 102).contains(byte)
  }
}

/// Validates raw URI-reference syntax without repairing or percent-encoding the input.
public struct URIReferenceFormatValidator: FormatValidator {
  public let formatName = "uri-reference"
  public func validate(_ value: String) -> Bool {
    URIFormatValidator.validateReference(value, requiresScheme: false)
  }
}
