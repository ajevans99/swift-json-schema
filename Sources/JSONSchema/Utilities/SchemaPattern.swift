/// A compiled regular expression from a schema.
package struct SchemaPattern: Sendable {
  private enum Matcher {
    case automaton(PatternAutomaton)
    case regex(Regex<AnyRegexOutput>)
  }

  // `Regex` isn't declared as `Sendable`, but matching doesn't change it.
  nonisolated(unsafe) private let matcher: Matcher

  /// Compiles a pattern and throws if it isn't valid.
  package init(_ pattern: String) throws {
    if let automaton = PatternAutomaton(pattern) {
      matcher = .automaton(automaton)
    } else {
      matcher = .regex(try Self.regex(pattern))
    }
  }

  /// Whether any part of a string matches.
  package func matches(_ string: String) -> Bool {
    switch matcher {
    case .automaton(let automaton): automaton.matches(string)
    case .regex(let regex): string.firstMatch(of: regex) != nil
    }
  }

  static func regex(_ pattern: String) throws -> Regex<AnyRegexOutput> {
    try Regex(pattern)
      .matchingSemantics(.unicodeScalar)
      .asciiOnlyDigits()
      .asciiOnlyWordCharacters()
  }
}
