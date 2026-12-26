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

  /// Values that share a place in a hash table have to be told apart one after the other.
  @Test(arguments: [
    ("", ""), ("id-", ""), ("member-", ""), ("https://example.com/items/", ""), ("user", "@e.com"),
  ])
  func spreadsSimilarStrings(prefix: String, suffix: String) {
    let values = (0 ..< 1_000).map { JSONValue.string("\(prefix)\($0)\(suffix)") }
    // Random places would leave about 790 different ones.
    #expect(Set(values.map { $0.quickHash % 2_048 }).count > 650)
  }

  /// All numbers with a huge exponent have the same quick hash.
  @Test func survivesCollisions() throws {
    let numbers = try (0 ..< 500)
      .map { JSONValue.numberLiteral(try JSONNumberLiteral("1e99999999999999999999\($0)")) }
    #expect(!numbers.hasDuplicates)
    #expect((numbers + [numbers[250]]).hasDuplicates)
  }
}
