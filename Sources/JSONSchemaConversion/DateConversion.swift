import Foundation
import JSONSchemaBuilder

/// A conversion for JSON Schema `date-time` format to `Foundation.Date`.
///
/// Accepts strings in ISO 8601 date-time format, e.g. "2023-05-01T12:34:56.789Z".
/// Returns a `Date` if parsing succeeds, otherwise fails validation.
public struct DateTimeConversion: Schemable {
  public static var schema: some JSONSchemaComponent<Date> {
    JSONString()
      .format("date-time")
      .compactMap { value in
        (agreesWithReader ? DateReader.dateTime(value) : nil) ?? formattedDateTime(value)
      }
  }

  private static func formattedDateTime(_ value: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.date(from: value)
  }

  /// Whether formatters read fractions of a second like ``DateReader``. Newer ones round them
  /// differently and keep more digits, but they also take a lot less time.
  private static let agreesWithReader: Bool = {
    let value = "2023-05-01T12:34:56.1239Z"
    return formattedDateTime(value) == DateReader.dateTime(value)
  }()
}

/// A conversion for JSON Schema `date` format to `Foundation.Date`.
///
/// Accepts strings in the format "yyyy-MM-dd" (e.g. "2023-05-01").
/// Returns a `Date` if parsing succeeds, otherwise fails validation.
public struct DateConversion: Schemable {
  public static var schema: some JSONSchemaComponent<Date> {
    JSONString()
      .format("date")
      .compactMap { value in
        if let date = DateReader.date(value) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.date(from: value)
      }
  }
}

/// A conversion for JSON Schema `time` format to `Foundation.DateComponents`.
///
/// Accepts strings in the format "hh:mm:ss(.sss)?(Z|+hh:mm)?" (e.g. "12:34:56.789Z").
/// Returns `DateComponents` if parsing succeeds, otherwise fails validation.
public struct TimeConversion: Schemable {
  public static var schema: some JSONSchemaComponent<DateComponents> {
    JSONString()
      .format("time")
      .compactMap { value in
        ((agreesWithReader ? DateReader.time(value) : nil) ?? formattedTime(value))
          .map { calendar.dateComponents(components, from: $0) }
      }
  }

  private static let components: Set<Calendar.Component> = [
    .hour, .minute, .second, .nanosecond, .timeZone,
  ]
  private static let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
  }()

  /// Basic ISO8601 time parsing (hh:mm:ss(.sss)?(Z|+hh:mm)?)
  private static func formattedTime(_ value: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [
      .withTime, .withColonSeparatorInTime, .withFractionalSeconds, .withTimeZone,
    ]
    return formatter.date(from: value)
  }

  /// Newer formatters also use another day, which affects how the nanoseconds are rounded.
  private static let agreesWithReader: Bool = {
    let value = "12:34:56.1239Z"
    return formattedTime(value) == DateReader.time(value)
  }()
}
