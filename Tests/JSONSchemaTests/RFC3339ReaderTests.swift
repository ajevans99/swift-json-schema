import Testing

@testable import JSONSchema

struct RFC3339ReaderTests {
  @Test(arguments: ["0000-02-29", "2000-02-29", "2024-12-31"])
  func datesRespectCalendarAndExactSyntax(date: String) {
    #expect(DateFormatValidator().validate(date))
    #expect(DateTimeFormatValidator().validate(date + "t00:00:00z"))
  }

  @Test(arguments: ["1900-02-29", "2024-02-30", "2024-01-00", "２０２４-01-01", "2024-01-01\n"])
  func invalidDatesAreRejected(date: String) {
    #expect(!DateFormatValidator().validate(date))
  }

  @Test(arguments: ["23:59:60Z", "00:59:60+01:00", "23:59:59.1234567891234z", "00:00:00-23:59"])
  func timesRespectOffsetsAndFractions(time: String) {
    #expect(TimeFormatValidator().validate(time))
  }

  @Test(arguments: [
    "23:59:61Z", "23:59:59.Z", "24:00:00Z", "00:00:00+24:00", "00:00:00", "00:00:00Z\n",
    "00:00:00.１Z",
  ])
  func invalidTimeSyntaxIsRejected(time: String) {
    #expect(!TimeFormatValidator().validate(time))
  }
}
