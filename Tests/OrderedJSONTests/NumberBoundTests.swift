import Foundation
import OrderedJSON
import Testing

struct NumberBoundTests {
  @Test func preparedBoundsMatchExactLiteralOrdering() throws {
    let tokens = [
      "-0", "0", "0.0", "0e3000", "-1", "1", "1.00", "1e0", "1.1",
      "-9223372036854775808", "9223372036854775807", "9223372036854775808",
      "9007199254740993", "1e999999999999999999999", "-1e999999999999999999999",
      "1e-99999999999999999999", "123456789012345678901234567890123456789",
    ]
    let literals = try tokens.map { try JSONNumberLiteral($0) }
    for first in literals {
      let bound = NumberBound(first)
      for second in literals {
        let expected: ComparisonResult =
          second < first
          ? .orderedAscending
          : first < second ? .orderedDescending : .orderedSame
        #expect(bound.order(of: second) == expected)
        #expect(bound.literal.rawValue == first.rawValue)
      }
    }
  }
}
