import Testing

@testable import JSONSchema

@Suite("Duplicate elements")
struct DuplicateElementTests {
  /// More elements than are compared with each other.
  private let distinct: [JSONValue] =
    (0 ..< 40).map { .integer($0) } + (0 ..< 40).map { .string("\($0)") } + [
      true, false, .null, [],
    ]

  @Test(arguments: [
    ("7.0", true), ("0.7e1", true), ("7.5", false), (#""7""#, true), (#""7 ""#, false),
    ("null", true), ("[]", true), ("[[]]", false), ("{}", false),
  ])
  func findsEqualElements(element: String, isDuplicate: Bool) throws {
    let element = try JSONValue.parse(element)
    #expect(!distinct.hasDuplicates)
    #expect((distinct + [element]).hasDuplicates == isDuplicate)
    #expect(([element] + distinct).hasDuplicates == isDuplicate)
    #expect([7, "7", .null, [], element].hasDuplicates == isDuplicate)
  }

  @Test func ignoresOrderOfMembers() {
    let element: JSONValue = ["a": 1, "b": [1, ["c": 2, "d": 3]]]
    #expect((distinct + [element, ["b": [1, ["d": 3, "c": 2]], "a": 1]]).hasDuplicates)
    #expect(!(distinct + [element, ["b": [["d": 3, "c": 2], 1], "a": 1]]).hasDuplicates)
    #expect(!(distinct + [element, ["a": [1, ["c": 2, "d": 3]], "b": 1]]).hasDuplicates)
  }

  /// All numbers with a huge exponent have the same quick hash.
  @Test func survivesCollisions() throws {
    let numbers = try (0 ..< 500)
      .map { JSONValue.numberLiteral(try JSONNumberLiteral("1e99999999999999999999\($0)")) }
    #expect(!numbers.hasDuplicates)
    #expect((numbers + [numbers[250]]).hasDuplicates)
  }
}
