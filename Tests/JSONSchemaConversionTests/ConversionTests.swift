import Foundation
import JSONSchema
import JSONSchemaBuilder
import JSONSchemaConversion
import Testing

struct ConversionTests {
  @Test
  func uuid() throws {
    let result = try Conversions.uuid.schema.parseAndValidate(
      "123e4567-e89b-12d3-a456-426614174000"
    )
    let expected = try #require(UUID(uuidString: "123e4567-e89b-12d3-a456-426614174000"))
    #expect(result == expected)
  }

  struct DocumentationExampleTests {
    @Schemable
    struct Bookmark {
      @SchemaOptions(.customSchema(Conversions.uuid))
      let id: UUID

      @SchemaOptions(.customSchema(Conversions.dateTime))
      let createdAt: Date

      @SchemaOptions(.customSchema(Conversions.url))
      let url: URL
    }

    @Test func parsingFoundationModel() throws {
      let json = """
        {
          "id": "123e4567-e89b-12d3-a456-426614174000",
          "createdAt": "2023-05-01T12:34:56.789Z",
          "url": "https://example.com"
        }
        """
      let bookmark = try Bookmark.schema.parseAndValidate(instance: json)
      let context = Context(
        dialect: .draft2020_12,
        formatValidators: DefaultFormatValidators.all
      )
      let validatedBookmark = try Bookmark.schema.parseAndValidate(
        instance: json,
        validationContext: context
      )

      for value in [bookmark, validatedBookmark] {
        #expect(value.id == UUID(uuidString: "123e4567-e89b-12d3-a456-426614174000"))
        #expect(value.createdAt == Date(timeIntervalSince1970: 1682944496.789))
        #expect(value.url.absoluteString == "https://example.com")
      }
    }

    @Test func conversionParsingIsSeparateFromFormatValidation() {
      let value: JSONValue = .string("not-a-uuid")
      #expect(Conversions.uuid.schema.definition().validate(value).isValid)
      #expect(throws: ParseAndValidateIssue.self) {
        try Conversions.uuid.schema.parseAndValidate(value)
      }
    }
  }

  @Test
  func dateTime() throws {
    let result = try Conversions.dateTime.schema.parseAndValidate(
      "2023-05-01T12:34:56.789Z"
    )
    #expect(result == Date(timeIntervalSince1970: 1682944496.789))
  }

  @Test
  func date() throws {
    let result = try Conversions.date.schema.parseAndValidate(
      "2023-05-01"
    )
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    let expected = try #require(formatter.date(from: "2023-05-01"))
    #expect(result == expected)
  }

  @Test
  func time() throws {
    let result = try Conversions.time.schema.parseAndValidate(
      "12:34:56.789Z"
    )
    #expect(result.day == nil)
    #expect(result.hour == 12)
    #expect(result.minute == 34)
    #expect(result.second == 56)
    #expect(result.nanosecond != nil)
    #expect(result.timeZone?.secondsFromGMT() == 0)
  }

  // Most dates and times are read without a formatter, which must not make a difference.

  @Test(arguments: [
    "2023-05-01T12:34:56.789Z", "2024-02-29T23:59:59.999+14:00", "2000-12-31T00:00:00.5-03:30",
    "1969-12-31T23:59:59.999Z", "1583-01-01T00:00:00.001Z", "9999-12-31T23:59:59.999-23:59",
    "2023-05-01T12:34:56.7899Z", "2023-05-01T12:34:56.789123456Z",
    // Formatters don't accept all of these, and some mean another date than one would expect.
    "1582-10-10T00:00:00.000Z", "2023-02-30T12:34:56.789Z", "2023-13-01T12:34:56.789Z",
    "2023-05-01T24:00:00.000Z", "2023-05-01T23:59:60.000Z", "2023-05-01T12:34:56.789+24:00",
    "2023-05-01T12:34:56.789+0200", "2023-05-01t12:34:56.789z", "2023-05-01T12:34:56.789Z!",
    "2023-05-01T12:34:56Z", "2023-05-01T12:34:56.Z", "2023-05-01", "",
  ])
  func dateTimesAreTheSameAsFromAFormatter(_ string: String) {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    #expect(
      Conversions.dateTime.schema.parse(.string(string)).value == formatter.date(from: string)
    )
  }

  @Test(arguments: [
    "2023-05-01", "2024-02-29", "1900-02-28", "2000-02-29", "1583-01-01", "9999-12-31",
    "1582-10-10", "1900-02-29", "2023-02-30", "2023-00-01", "2023-1-1", "2023-05-01Z", "",
  ])
  func datesAreTheSameAsFromAFormatter(_ string: String) {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    #expect(Conversions.date.schema.parse(.string(string)).value == formatter.date(from: string))
  }

  @Test(arguments: [
    "12:34:56.789Z", "00:00:00.000Z", "23:59:59.999Z", "00:30:00.1+02:00", "23:30:00.25-05:45",
    "24:00:00.000Z", "12:34:56Z", "12:34:56.789", "1:34:56.789Z", "",
  ])
  func timesAreTheSameAsFromAFormatter(_ string: String) throws {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [
      .withTime, .withColonSeparatorInTime, .withFractionalSeconds, .withTimeZone,
    ]
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
    let expected = formatter.date(from: string)
      .map {
        calendar.dateComponents([.hour, .minute, .second, .nanosecond, .timeZone], from: $0)
      }
    #expect(Conversions.time.schema.parse(.string(string)).value == expected)
  }

  @Test
  func url() throws {
    let result = try Conversions.url.schema.parseAndValidate(
      "https://example.com"
    )
    #expect(result == URL(string: "https://example.com"))
  }
}
