import Foundation

/// Reads dates and times in the notation that almost all of them have, such as
/// `2023-05-01T12:34:56.789Z`.
///
/// The results are the same as those of a formatter, but creating one can take more than a thousand
/// times as long. Formatters accept other notations too. What those mean is up to them, and so are
/// fractions of a second in newer versions of Foundation.
struct DateReader {
  private let characters: UnsafeBufferPointer<UInt8>
  private var position = 0

  private init(_ characters: UnsafeBufferPointer<UInt8>) { self.characters = characters }

  /// Reads a date and a time, like a formatter for internet date-times with fractional seconds.
  static func dateTime(_ string: String) -> Date? {
    read(string) {
      guard let day = $0.day(), $0.skip("T"), let time = $0.time() else { return nil }
      return day + time
    }
  }

  /// Reads a date, which starts at midnight in UTC.
  static func date(_ string: String) -> Date? {
    read(string) { $0.day() }
  }

  /// Reads a time. Formatters use the first day of the year 2000 if there is no date.
  static func time(_ string: String) -> Date? {
    read(string) { $0.time().map { $0 + 946_684_800_000 } }
  }

  /// Makes a date from the milliseconds since 1970 that `body` reads, if nothing comes after them.
  private static func read(_ string: String, _ body: (inout DateReader) -> Int64?) -> Date? {
    var string = string
    let milliseconds = string.withUTF8 { characters -> Int64? in
      var reader = DateReader(characters)
      let milliseconds = body(&reader)
      return reader.position == characters.count ? milliseconds : nil
    }
    return milliseconds.map { Date(timeIntervalSince1970: Double($0) / 1000) }
  }

  // MARK: - Parts, in milliseconds

  /// Reads a date, as the time from 1970 to its start.
  private mutating func day() -> Int64? {
    guard let year = number(digits: 4), skip("-"),
      let month = number(digits: 2), skip("-"),
      let day = number(digits: 2),
      // The calendar was a different one before.
      year > 1582, 1 ... 12 ~= month, day >= 1
    else { return nil }
    let isLeapYear = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
    let lastDay: Int64 =
      switch month {
      case 2: isLeapYear ? 29 : 28
      case 4, 6, 9, 11: 30
      default: 31
      }
    guard day <= lastDay else { return nil }

    // Leap days are the last ones of years that start in March.
    let years = month > 2 ? year : year - 1
    let months = month > 2 ? month - 3 : month + 9
    let leapDays = years / 4 - years / 100 + years / 400
    let days = years * 365 + leapDays + (months * 153 + 2) / 5 + day - 1
    return (days - 719_468) * 86_400_000
  }

  /// Reads a time, from the start of the day in UTC.
  private mutating func time() -> Int64? {
    guard let hours = number(digits: 2), hours < 24, skip(":"),
      let minutes = number(digits: 2), minutes < 60, skip(":"),
      let seconds = number(digits: 2), seconds < 60, skip("."),
      let milliseconds = milliseconds(),
      let offset = offset()
    else { return nil }
    return ((hours * 60 + minutes - offset) * 60 + seconds) * 1000 + milliseconds
  }

  /// Reads the fraction of a second. Digits after the third one are ignored.
  private mutating func milliseconds() -> Int64? {
    var milliseconds: Int64 = 0
    var count = 0
    while let digit = number(digits: 1) {
      if count < 3 { milliseconds = milliseconds * 10 + digit }
      count += 1
    }
    guard 1 ... 9 ~= count else { return nil }
    while count < 3 {
      milliseconds *= 10
      count += 1
    }
    return milliseconds
  }

  /// Reads the offset from UTC, in minutes.
  private mutating func offset() -> Int64? {
    if skip("Z") { return 0 }
    let isAhead = skip("+")
    guard isAhead || skip("-"),
      let hours = number(digits: 2), hours < 24, skip(":"),
      let minutes = number(digits: 2), minutes < 60
    else { return nil }
    return (hours * 60 + minutes) * (isAhead ? 1 : -1)
  }

  // MARK: - Characters

  private mutating func skip(_ character: Unicode.Scalar) -> Bool {
    guard position < characters.count, characters[position] == UInt8(ascii: character) else {
      return false
    }
    position += 1
    return true
  }

  private mutating func number(digits: Int) -> Int64? {
    guard position + digits <= characters.count else { return nil }
    var number: Int64 = 0
    for index in position ..< position + digits {
      let digit = characters[index] &- UInt8(ascii: "0")
      guard digit < 10 else { return nil }
      number = number * 10 + Int64(digit)
    }
    position += digits
    return number
  }
}
