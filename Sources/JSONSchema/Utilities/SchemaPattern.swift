/// A compiled regular expression from a schema.
package final class SchemaPattern: Sendable {
  private let automaton: PatternAutomaton?
  // `Regex` isn't declared as `Sendable`, but matching doesn't change it.
  nonisolated(unsafe) private let regex: Regex<AnyRegexOutput>?

  /// Compiles a pattern and throws if it isn't valid.
  package init(_ pattern: String) throws {
    automaton = PatternAutomaton(pattern)
    regex = automaton == nil ? try Self.regex(pattern) : nil
  }

  /// Whether any part of a string matches.
  package func matches(_ string: String) -> Bool {
    if let automaton { return automaton.matches(string) }
    return matchesRegex(string)
  }

  // Inlining this would reserve memory for it even if there is an automaton.
  @inline(never)
  private func matchesRegex(_ string: String) -> Bool {
    regex.map { string.firstMatch(of: $0) != nil } ?? false
  }

  static func regex(_ pattern: String) throws -> Regex<AnyRegexOutput> {
    try Regex(pattern)
      .matchingSemantics(.unicodeScalar)
      .asciiOnlyDigits()
      .asciiOnlyWordCharacters()
  }
}
