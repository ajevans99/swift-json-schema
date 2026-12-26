/// Finds out whether a string contains a match of a regular expression.
///
/// Swift's `Regex` takes about a microsecond to match even a short string, and many times that to
/// compile. Most patterns in schemas only use character sets, groups, alternatives and repetition
/// though. Those are matched by a nondeterministic automaton with one state per character that the
/// expression can consume, which needs time in proportion to the length of the string.
///
/// The initializer returns `nil` for every expression that it doesn't fully understand, including
/// invalid ones. Everything else means the same as for a `Regex` with Unicode scalar semantics, and
/// ASCII digits and word characters.
final class PatternAutomaton: Sendable {
  /// A set of up to 256 states.
  typealias States = SIMD4<UInt64>

  fileprivate struct State: Sendable {
    let characters: CharacterSet
    /// The states that can consume the character after this one's.
    var successors = States()
  }

  private let states: [State]
  /// The states that can consume the first character of a match which begins anywhere.
  private let starts: States
  /// The same for a match at the beginning of the string.
  private let startsAtBeginning: States
  /// The states that can consume the last character of a match which ends anywhere.
  private let ends: States
  /// The same for a match that has to end where the string does.
  private let endsAtEnd: States
  private let matchesEverything: Bool
  private let matchesEmptyString: Bool

  init?(_ pattern: String) {
    var pattern = pattern
    var builder = Builder()
    let isUnderstood = pattern.withUTF8 { characters in
      var parser = Parser(characters: characters)
      return parser.parse(into: &builder)
    }
    guard isUnderstood else { return nil }
    states = builder.states
    starts = builder.starts
    startsAtBeginning = builder.startsAtBeginning
    ends = builder.ends
    endsAtEnd = builder.endsAtEnd
    matchesEverything = builder.matchesEverything
    matchesEmptyString = builder.matchesEmptyString
  }

  func matches(_ string: String) -> Bool {
    if matchesEverything { return true }
    if let result = string.utf8.withContiguousStorageIfAvailable(matches) { return result }
    var string = string
    return string.withUTF8(matches)
  }

  private func matches(_ string: UnsafeBufferPointer<UInt8>) -> Bool {
    guard !string.isEmpty else { return matchesEmptyString }
    return states.withUnsafeBufferPointer { states in
      var candidates = startsAtBeginning
      var index = 0
      while true {
        let character = CharacterSet.Element(in: string, at: &index)
        var consumers = States()
        var next = starts
        for state in StatesIterator(candidates)
        where states[state].characters.contains(character) {
          consumers.insert(state)
          next |= states[state].successors
        }
        if consumers.intersects(ends) { return true }
        if index == string.count { return consumers.intersects(endsAtEnd) }
        if next == States() { return false }
        candidates = next
      }
    }
  }
}

// MARK: - Character sets

extension PatternAutomaton {
  /// A set of Unicode scalars that treats most non-ASCII ones alike.
  fileprivate struct CharacterSet: Sendable, Equatable {
    /// An ASCII character, or a kind of others.
    struct Element {
      let value: UInt8

      static let newline = Element(value: 128)
      static let whitespace = Element(value: 129)
      static let other = Element(value: 130)

      init(value: UInt8) { self.value = value }

      /// The character at an index in valid UTF-8, which is moved to the next one.
      @inline(__always)
      init(in string: UnsafeBufferPointer<UInt8>, at index: inout Int) {
        let byte = string[index]
        if byte < 0x80 {
          index += 1
          self.init(value: byte)
        } else {
          self.init(decoding: byte, in: string, at: &index)
        }
      }

      private init(
        decoding first: UInt8,
        in string: UnsafeBufferPointer<UInt8>,
        at index: inout Int
      ) {
        let length = first < 0xE0 ? 2 : first < 0xF0 ? 3 : 4
        var scalar = UInt32(first) & (0xFF >> UInt32(length + 1))
        for offset in 1 ..< length {
          scalar = scalar << 6 | UInt32(string[index + offset] & 0x3F)
        }
        index += length
        switch scalar {
        case 0x85, 0x2028, 0x2029: self = .newline
        case 0xA0, 0x1680, 0x2000 ... 0x200A, 0x202F, 0x205F, 0x3000: self = .whitespace
        default: self = .other
        }
      }
    }

    // The values of elements from 0, 64 and 128 up.
    private var first: UInt64 = 0
    private var second: UInt64 = 0
    private var third: UInt64 = 0

    @inline(__always)
    func contains(_ element: Element) -> Bool {
      let word = element.value < 64 ? first : element.value < 128 ? second : third
      return word >> UInt64(element.value % 64) & 1 == 1
    }

    mutating func insert(_ element: Element) {
      let bit = UInt64(1) &<< UInt64(element.value % 64)
      switch element.value {
      case ..<64: first |= bit
      case ..<128: second |= bit
      default: third |= bit
      }
    }

    mutating func insert(_ range: ClosedRange<UInt8>) {
      for value in range { insert(Element(value: value)) }
    }

    mutating func formUnion(_ other: CharacterSet) {
      first |= other.first
      second |= other.second
      third |= other.third
    }

    var inverted: CharacterSet {
      var result = CharacterSet()
      result.first = ~first
      result.second = ~second
      result.third = ~third & 0b111
      return result
    }

    init() {}

    init(_ character: UInt8) { insert(Element(value: character)) }

    static let digits: CharacterSet = {
      var set = CharacterSet()
      set.insert(UInt8(ascii: "0") ... UInt8(ascii: "9"))
      return set
    }()

    static let wordCharacters: CharacterSet = {
      var set = digits
      set.insert(UInt8(ascii: "a") ... UInt8(ascii: "z"))
      set.insert(UInt8(ascii: "A") ... UInt8(ascii: "Z"))
      set.insert(Element(value: UInt8(ascii: "_")))
      return set
    }()

    private static let newlines: CharacterSet = {
      var set = CharacterSet()
      set.insert(0x0A ... 0x0D)
      set.insert(.newline)
      return set
    }()

    static let whitespace: CharacterSet = {
      var set = newlines
      set.insert(Element(value: 0x09))
      set.insert(Element(value: 0x20))
      set.insert(.whitespace)
      return set
    }()

    /// What `.` matches.
    static let allButNewlines = newlines.inverted
  }
}

// MARK: - Sets of states

extension SIMD4<UInt64> {
  fileprivate mutating func insert(_ state: Int) {
    self[state / 64] |= 1 &<< UInt64(state % 64)
  }

  @inline(__always)
  fileprivate func intersects(_ other: Self) -> Bool { self & other != Self() }
}

private struct StatesIterator: Sequence, IteratorProtocol {
  private var remaining: PatternAutomaton.States
  private var word = 0

  @inline(__always)
  init(_ states: PatternAutomaton.States) { remaining = states }

  @inline(__always)
  mutating func next() -> Int? {
    while word < 4 {
      let bits = remaining[word]
      if bits != 0 {
        remaining[word] = bits & (bits &- 1)
        return word * 64 + bits.trailingZeroBitCount
      }
      word += 1
    }
    return nil
  }
}

// MARK: - Construction

extension PatternAutomaton {
  /// The states of a part of an expression.
  fileprivate struct Fragment {
    /// The states that can consume the first and the last character.
    var first = States()
    var last = States()
    /// Whether the part can match without consuming anything.
    var isOptional = true
  }

  fileprivate struct Builder {
    var states: [State] = []
    var starts = States()
    var startsAtBeginning = States()
    var ends = States()
    var endsAtEnd = States()
    var matchesEverything = false
    var matchesEmptyString = false

    /// Adds a state, unless there are too many.
    mutating func add(_ characters: CharacterSet) -> Fragment? {
      guard states.count < States.scalarCount * 64 else { return nil }
      var state = States()
      state.insert(states.count)
      states.append(State(characters: characters))
      return Fragment(first: state, last: state, isOptional: false)
    }

    /// Lets `next` follow the last characters of a fragment.
    mutating func connect(_ last: States, to next: States) {
      for state in StatesIterator(last) { states[state].successors |= next }
    }

    mutating func append(_ next: Fragment, to fragment: inout Fragment) {
      connect(fragment.last, to: next.first)
      if fragment.isOptional { fragment.first |= next.first }
      fragment.last = next.isOptional ? fragment.last | next.last : next.last
      fragment.isOptional = fragment.isOptional && next.isOptional
    }
  }

  /// Reads an expression and adds its states to a builder. Every method returns `nil` or `false`
  /// for anything unusual.
  fileprivate struct Parser {
    let characters: UnsafeBufferPointer<UInt8>
    private var index = 0
    private var depth = 0

    init(characters: UnsafeBufferPointer<UInt8>) { self.characters = characters }

    private var next: UInt8? { index < characters.count ? characters[index] : nil }

    private func isNext(_ character: Unicode.Scalar, after offset: Int = 0) -> Bool {
      index + offset < characters.count && characters[index + offset] == UInt8(ascii: character)
    }

    private mutating func skip(_ character: Unicode.Scalar) -> Bool {
      guard isNext(character) else { return false }
      index += 1
      return true
    }

    mutating func parse(into builder: inout Builder) -> Bool {
      guard !characters.isEmpty else { return false }
      repeat {
        // Anchors are only supported around whole alternatives.
        let isAnchoredAtStart = skip("^")
        guard let fragment = parseSequence(into: &builder) else { return false }
        let isAnchoredAtEnd = skip("$")
        guard isAnchoredAtStart || isAnchoredAtEnd || !fragment.isEmpty else { return false }

        builder.startsAtBeginning |= fragment.first
        if !isAnchoredAtStart { builder.starts |= fragment.first }
        if isAnchoredAtEnd {
          builder.endsAtEnd |= fragment.last
        } else {
          builder.ends |= fragment.last
        }
        if fragment.isOptional {
          builder.matchesEmptyString = true
          if !isAnchoredAtStart || !isAnchoredAtEnd { builder.matchesEverything = true }
        }
      } while skip("|")
      return index == characters.count
    }

    /// Parses up to the end of an alternative.
    private mutating func parseSequence(into builder: inout Builder) -> Fragment? {
      var result = Fragment()
      while let character = next {
        switch character {
        case UInt8(ascii: "|"), UInt8(ascii: ")"), UInt8(ascii: "$"): return result
        default:
          guard let fragment = parseRepetition(into: &builder) else { return nil }
          builder.append(fragment, to: &result)
        }
      }
      return result
    }

    private mutating func parseRepetition(into builder: inout Builder) -> Fragment? {
      let start = index
      let firstState = builder.states.count
      guard var result = parseAtom(into: &builder), let (minimum, maximum) = parseQuantifier()
      else { return nil }
      let end = index
      let isSingleCharacter = !result.isOptional && builder.states.count == firstState + 1

      // Each repetition needs its own states. All after the required ones can be the last.
      var copy = result
      for count in 1 ..< (maximum ?? max(minimum, 1)) {
        guard !copy.isOptional else { return nil }
        var next: Fragment?
        if isSingleCharacter {
          next = builder.add(builder.states[firstState].characters)
        } else {
          index = start
          next = parseAtom(into: &builder)
        }
        guard let next else { return nil }
        builder.connect(copy.last, to: next.first)
        result.last = count < minimum ? next.last : result.last | next.last
        copy = next
      }
      index = end

      if maximum == nil { builder.connect(copy.last, to: copy.first) }
      if minimum == 0 { result.isOptional = true }
      return result
    }

    /// Returns how often the last atom may occur, without a maximum if there is none.
    private mutating func parseQuantifier() -> (minimum: Int, maximum: Int?)? {
      let result: (minimum: Int, maximum: Int?)
      switch next {
      case UInt8(ascii: "*"): result = (0, nil)
      case UInt8(ascii: "+"): result = (1, nil)
      case UInt8(ascii: "?"): result = (0, 1)
      case UInt8(ascii: "{"):
        index += 1
        guard let minimum = parseNumber() else { return nil }
        if !skip(",") {
          result = (minimum, minimum)
        } else if isNext("}") {
          result = (minimum, nil)
        } else {
          guard let maximum = parseNumber(), minimum <= maximum else { return nil }
          result = (minimum, maximum)
        }
        guard isNext("}"), result.maximum != 0 else { return nil }
      default: return (1, 1)
      }
      index += 1
      // Whether a quantifier is eager doesn't affect whether there is a match.
      _ = skip("?")
      switch next {
      case UInt8(ascii: "*"), UInt8(ascii: "+"), UInt8(ascii: "?"), UInt8(ascii: "{"): return nil
      default: return result
      }
    }

    private mutating func parseNumber() -> Int? {
      let start = index
      var number = 0
      while let digit = next, UInt8(ascii: "0") ... UInt8(ascii: "9") ~= digit {
        number = number * 10 + Int(digit - UInt8(ascii: "0"))
        index += 1
        guard number <= 1000 else { return nil }
      }
      return index > start ? number : nil
    }

    private mutating func parseAtom(into builder: inout Builder) -> Fragment? {
      guard let character = next else { return nil }
      index += 1
      switch character {
      case UInt8(ascii: "("): return parseGroup(into: &builder)
      case UInt8(ascii: "["): return parseCharacterSet().flatMap { builder.add($0) }
      case UInt8(ascii: "\\"):
        switch parseEscape() {
        case .character(let character): return builder.add(CharacterSet(character))
        case .set(let set): return builder.add(set)
        case nil: return nil
        }
      case UInt8(ascii: "."): return builder.add(.allButNewlines)
      case UInt8(ascii: "^"), UInt8(ascii: "*"), UInt8(ascii: "+"), UInt8(ascii: "?"),
        UInt8(ascii: "{"), UInt8(ascii: "}"), UInt8(ascii: "]"):
        return nil
      case UInt8(ascii: "<") where isNext("{"): return nil
      case 0x20 ..< 0x7F: return builder.add(CharacterSet(character))
      default: return nil
      }
    }

    private mutating func parseGroup(into builder: inout Builder) -> Fragment? {
      if skip("?"), !skip(":") { return nil }
      guard depth < 16 else { return nil }
      depth += 1
      defer { depth -= 1 }

      var result: Fragment?
      repeat {
        guard let alternative = parseSequence(into: &builder), !alternative.isEmpty else {
          return nil
        }
        if let other = result {
          result = Fragment(
            first: other.first | alternative.first,
            last: other.last | alternative.last,
            isOptional: other.isOptional || alternative.isOptional
          )
        } else {
          result = alternative
        }
      } while skip("|")
      return skip(")") ? result : nil
    }

    private enum Escape {
      case character(UInt8)
      case set(CharacterSet)
    }

    /// Parses what comes after a backslash.
    private mutating func parseEscape() -> Escape? {
      guard let character = next else { return nil }
      index += 1
      switch character {
      // `Regex` lets the inverse of the first two consume "\r\n" at once, unlike any other set.
      case UInt8(ascii: "d"): return .set(.digits)
      case UInt8(ascii: "w"): return .set(.wordCharacters)
      case UInt8(ascii: "s"): return .set(.whitespace)
      case UInt8(ascii: "S"): return .set(CharacterSet.whitespace.inverted)
      case UInt8(ascii: "t"): return .character(0x09)
      case UInt8(ascii: "n"): return .character(0x0A)
      case UInt8(ascii: "r"): return .character(0x0D)
      case UInt8(ascii: "a") ... UInt8(ascii: "z"), UInt8(ascii: "A") ... UInt8(ascii: "Z"),
        UInt8(ascii: "0") ... UInt8(ascii: "9"):
        return nil
      case 0x20 ..< 0x7F: return .character(character)
      default: return nil
      }
    }

    /// Parses what comes after an opening bracket.
    private mutating func parseCharacterSet() -> CharacterSet? {
      let isInverted = skip("^")
      let start = index
      var result = CharacterSet()
      while let character = next, character != UInt8(ascii: "]") {
        let isFirst = index == start
        index += 1
        var lower = character
        // Two of these in a row are an operator that combines sets.
        switch character {
        case UInt8(ascii: "&"), UInt8(ascii: "~"), UInt8(ascii: "-"):
          guard next != character else { return nil }
        default: break
        }
        switch character {
        case UInt8(ascii: "\\"):
          switch parseEscape() {
          case .character(let character): lower = character
          case .set(let set):
            // A range can't begin with a set.
            guard !isNext("-") || isNext("]", after: 1) else { return nil }
            result.formUnion(set)
            continue
          case nil: return nil
          }
        case UInt8(ascii: "-"):
          guard isFirst || isNext("]") else { return nil }
        case UInt8(ascii: ":"):
          guard !isFirst else { return nil }
        case UInt8(ascii: "["): return nil
        case 0x20 ..< 0x7F: break
        default: return nil
        }

        guard isNext("-"), !isNext("]", after: 1) else {
          result.insert(CharacterSet.Element(value: lower))
          continue
        }
        index += 1
        guard var upper = next else { return nil }
        index += 1
        switch upper {
        case UInt8(ascii: "\\"):
          guard case .character(let character) = parseEscape() else { return nil }
          upper = character
        case UInt8(ascii: "-"), UInt8(ascii: "["): return nil
        case 0x20 ..< 0x7F:
          guard next != upper else { return nil }
        default: return nil
        }
        guard lower <= upper else { return nil }
        result.insert(lower ... upper)
      }
      guard index > start, skip("]") else { return nil }
      return isInverted ? result.inverted : result
    }
  }
}

extension PatternAutomaton.Fragment {
  /// Whether there are no states, rather than only optional ones.
  fileprivate var isEmpty: Bool { first == PatternAutomaton.States() }
}
