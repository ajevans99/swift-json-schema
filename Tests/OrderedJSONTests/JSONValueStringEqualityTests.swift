import OrderedJSON
import Testing

@Suite("JSONValue string equality")
struct JSONValueStringEqualityTests {
  @Test func comparesScalarsVerbatim() {
    let composed = JSONValue.string("\u{E4}")
    let decomposed = JSONValue.string("a\u{308}")
    #expect(composed != decomposed)
    #expect(Set([composed, decomposed]).count == 2)
  }

  @Test(arguments: ["", "a", "short é", String(repeating: "é日本😀", count: 20)])
  func equalStringsAreEqualAndHashEqually(text: String) {
    let left = JSONValue.string(text)
    let right = JSONValue.string(String(decoding: Array(text.utf8), as: UTF8.self))
    #expect(left == right)
    #expect(left.hashValue == right.hashValue)
    #expect(Set([left, right]).count == 1)
  }

  @Test func differsOnLengthAndFinalScalar() {
    let long = String(repeating: "é日本😀", count: 20)
    #expect(JSONValue.string(long) != .string(long + "a"))
    #expect(JSONValue.string(long + "a") != .string(long + "b"))
    #expect(JSONValue.string("") != .string("\u{0}"))
  }
}
