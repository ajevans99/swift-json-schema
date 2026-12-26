import Testing

@testable import JSONSchema

struct SchemaPatternTests {
  private static let inputs = [
    "", "a", "b", "ab", "aab", "abc", "ABC-123456", "ABC-12345", "item-42", "item-", "x/y",
    "/a/b", "/a/b/c", "//", "-", "--", "_", "1.2", "3.1.10", "a b", " a", "a\n", "\n", "\r\n",
    "é", "aé", "éa", "\u{a0}", "\u{2028}", "👩‍👧", "]", "^", "$", "a.b", "\\", "aaaaaa", "abcabc",
  ]

  @Test(arguments: [
    "a", "^a", "a$", "^a$", "^$", "^", "$", ".", "^.$", "^..$", "^a|b$", "^$|^a+$", "^(a|b)+$",
    "^[a-z][a-z0-9-]{2,15}$", "^[A-Z]{3}-[0-9]{6}$", #"^3\.1\.\d+$"#, "^(/[a-z]+){1,2}$",
    "^item-[0-9]+$", "^[^a-z]+$", "[^a]", #"\s"#, #"^\S+$"#, #"^[\w.-]+$"#, #"^[^\s/]*$"#,
    "^[]$", "^[-a]+$", "^[a-]+$", "^[ -~]*$", #"^[\]\\^$]$"#, "^(?:a(?:b|c)?)+$", "^(a?b?)*c$",
    "a{2}b", "^a*?b??$", "^a{1,4}$", "^a{4,}$", "^(aa){3}$",
  ])
  func agreesWithRegex(pattern: String) throws {
    let regex = try? SchemaPattern.regex(pattern)
    guard let compiled = try? SchemaPattern(pattern) else {
      #expect(regex == nil)
      return
    }
    for input in Self.inputs {
      #expect(
        try compiled.matches(input) == (input.firstMatch(of: #require(regex)) != nil),
        "\(input)"
      )
    }
  }

  @Test(arguments: [
    ("^a{1,64}$", 1 ... 64), ("^a{65}$", 65 ... 65), ("^(aa){100}$", 200 ... 200),
    ("^a{0,256}$", 0 ... 256),
  ])
  func countsBeyondOneMachineWord(pattern: String, lengths: ClosedRange<Int>) throws {
    let compiled = try #require(PatternAutomaton(pattern))
    for length in [0, 1, 2, 63, 64, 65, 66, 199, 200, 201, 256, 257] {
      let input = String(repeating: "a", count: length)
      #expect(compiled.matches(input) == lengths.contains(length), "\(length)")
    }
  }

  /// Expressions that mean something else than they seem to, or nothing at all.
  @Test(arguments: [
    "(?=a)", "(?!a)", "(?<name>a)", "(?i)a", #"(a)\1"#, #"\bab"#, #"\p{L}"#, #"\D"#, #"\W"#,
    "é", "a*+", "a{1", "a{,3}", "a{2,1}", "a**", "[z-a]", "[a&&b]", "[a--b]", "[ -~~a]", "[[a]]",
    "[:a:]", #"[a-\d]"#, #"[\d-a]"#, "[a", "(a", "a)", "()", "a^", "a$b", "(^a)", "<{a}>", "a{300}",
  ])
  func leavesUnusualExpressionsToRegex(pattern: String) {
    #expect(PatternAutomaton(pattern) == nil)
  }

  @Test(arguments: ["^(a+)+$", "^(a|aa)*$", "^(a*)*b$", "^([a-z]+[0-9]*)+$"])
  func needsLinearTimeForNestedRepetition(pattern: String) throws {
    let compiled = try #require(PatternAutomaton(pattern))
    #expect(!compiled.matches(String(repeating: "a", count: 10_000) + "!"))
  }

  @Test func wordCharactersDoNotDependOnWhatFollows() throws {
    let pattern = try SchemaPattern(#"^\w"#)
    for character in ["a", "9", "_"] {
      #expect(pattern.matches(character + "\u{4E00}"))
    }
  }
}
