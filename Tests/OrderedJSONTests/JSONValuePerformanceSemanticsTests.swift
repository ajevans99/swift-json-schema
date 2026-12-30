import OrderedJSON
import Testing

struct JSONValuePerformanceSemanticsTests {
  @Test func equalityPreservesOrderIndependenceAndExactScalars() throws {
    let left = try JSONValue.parse(#"{"a":1,"é":[1,2],"e\u0301":true}"#)
    let sameOrder = try JSONValue.parse(#"{"a":1.0,"é":[1.0,2],"e\u0301":true}"#)
    let differentOrder = try JSONValue.parse(#"{"e\u0301":true,"a":1,"é":[1,2]}"#)
    let differentValue = try JSONValue.parse(#"{"e\u0301":false,"a":1,"é":[1,2]}"#)
    #expect(left == sameOrder)
    #expect(left == differentOrder)
    #expect(Set([left, sameOrder, differentOrder]).count == 1)
    #expect(left != differentValue)
  }

  @Test func keyOrderingMatchesUnicodeScalars() {
    let values = ["", "z", "e\u{301}", "é", "漢", "😀", "\u{10FFFF}", "\u{0}", "\u{80}"]
    for first in values {
      for second in values {
        #expect(
          (JSONKey(first) < JSONKey(second))
            == first.unicodeScalars.lexicographicallyPrecedes(second.unicodeScalars)
        )
      }
    }
  }

  @Test func humanDescriptionRetainsNumberSpellingAndContainerOrder() throws {
    let value = try JSONValue.parse(#"{"b":[1.00,{"a":"é"}],"a":null}"#)
    #expect(value.description == #"{"b": [1.00, {"a": "é"}], "a": null}"#)
    #expect(try value.serialized() == #"{"b":[1.00,{"a":"é"}],"a":null}"#)
  }
}
