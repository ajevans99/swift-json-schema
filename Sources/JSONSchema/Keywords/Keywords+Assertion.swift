import OrderedCollections
import OrderedJSON

/// A keyword that checks the instance on its own.
///
/// Evaluations only find out whether it accepts an instance. What is wrong with an instance is
/// worked out when someone reads the error, which few do: branches of `anyOf` that don't apply
/// fail all the time.
protocol AssertionKeyword: Keyword, FailureSource, InstanceCheck {
  /// What is wrong with an instance that the keyword doesn't accept.
  func issue(with instance: JSONValue) -> ValidationIssue
}

extension AssertionKeyword {
  package var role: KeywordRole { .check(self) }

  package func evaluate(
    _ instance: JSONValue,
    beside siblings: inout SiblingResults,
    in evaluation: inout Evaluation
  ) -> Evaluation.Outcome {
    accepts(instance) ? .valid : evaluation.fail(self)
  }

  func issue(with instance: JSONValue, detail: Int) -> ValidationIssue { issue(with: instance) }
}

protocol ValidationVocabularyKeyword: Keyword, FailureSource {}

extension ValidationVocabularyKeyword {
  package static var vocabulary: String {
    "https://json-schema.org/draft/2020-12/vocab/validation"
  }
}

protocol ValidationKeyword: ValidationVocabularyKeyword, AssertionKeyword {}

protocol FormatKeyword: AssertionKeyword {}

extension FormatKeyword {
  package static var vocabulary: String {
    "https://json-schema.org/draft/2020-12/vocab/format-annotation"
  }
}

extension Keywords {
  package final class TypeKeyword: ValidationKeyword {
    package static let name = "type"

    package let value: JSONValue
    package let context: KeywordContext

    let types: TypeSet

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.types =
        switch value {
        case .string(let name): TypeSet(named: name)
        case .array(let names):
          names.reduce(into: []) { types, name in
            if case .string(let name) = name { types.formUnion(TypeSet(named: name)) }
          }
        default: []
        }
    }

    package func accepts(_ instance: JSONValue) -> Bool { types.contains(typeOf: instance) }

    func issue(with instance: JSONValue) -> ValidationIssue {
      let names = value.array ?? [value]
      return .typeMismatch(
        expected: names.compactMap { $0.string.flatMap(JSONType.init(rawValue:)) },
        actual: instance.primitive
      )
    }
  }

  package final class Enum: ValidationKeyword {
    package static let name = "enum"

    package let value: JSONValue
    package let context: KeywordContext

    private let strings: NameTable
    private let otherCases: [JSONValue]
    /// The other cases again, if there are too many to go through.
    private let indexedCases: Set<JSONValue>?
    /// The number of elements or members that the largest case has.
    private let maximumCount: Int

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      let cases = value.array ?? []
      self.strings = NameTable(cases.lazy.compactMap(\.string).map(JSONKey.init(_:)))
      self.otherCases = cases.filter { $0.string == nil }
      self.indexedCases = otherCases.count >= 32 ? Set(otherCases) : nil
      self.maximumCount = otherCases.lazy.map(\.count).max() ?? 0
    }

    package func accepts(_ instance: JSONValue) -> Bool {
      if case .string(let string) = instance {
        return strings.position(of: JSONKey(string)) != nil
      }
      guard let indexedCases else { return otherCases.contains(instance) }
      // Looking for it takes time for everything inside of the instance.
      return instance.count <= maximumCount && indexedCases.contains(instance)
    }

    func issue(with instance: JSONValue) -> ValidationIssue {
      .notEnumCase(value: instance, allowedValues: value.array ?? [])
    }
  }

  package final class Constant: ValidationKeyword {
    package static let name = "const"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }

    package func accepts(_ instance: JSONValue) -> Bool { instance == value }

    func issue(with instance: JSONValue) -> ValidationIssue {
      .constantMismatch(expected: value, actual: instance)
    }
  }
}

// MARK: - Numbers

/// The value of a keyword that limits numbers.
struct NumericLimit {
  let literal: JSONNumberLiteral
  let bound: NumberBound

  init?(_ value: JSONValue) {
    guard case .numberLiteral(let literal) = value else { return nil }
    self.literal = literal
    self.bound = NumberBound(literal)
  }
}

/// A keyword that only accepts numbers on one side of its value.
protocol NumericLimitKeyword: ValidationVocabularyKeyword, InstanceCheck {
  /// `nil` if the value isn't a number, which makes it impossible to evaluate any instance.
  var limit: NumericLimit? { get }

  /// Whether a number is accepted that is less than, equal to or greater than the limit, which is
  /// the case if `order` is negative, zero or positive.
  static func accepts(order: Int) -> Bool
  static func issue(with number: JSONNumberLiteral, limit: JSONNumberLiteral) -> ValidationIssue
}

extension NumericLimitKeyword {
  package var role: KeywordRole { limit == nil ? .other(.keywords) : .check(self) }

  package func accepts(_ instance: JSONValue) -> Bool {
    guard case .numberLiteral(let number) = instance, let limit else { return true }
    return Self.accepts(order: limit.bound.order(of: number))
  }

  package func evaluate(
    _ instance: JSONValue,
    beside siblings: inout SiblingResults,
    in evaluation: inout Evaluation
  ) -> Evaluation.Outcome {
    guard limit != nil else {
      return evaluation.fail(
        self,
        .numericValidationFailure(reason: "'\(Self.name)' must be a number")
      )
    }
    return accepts(instance) ? .valid : evaluation.fail(self)
  }

  func issue(with instance: JSONValue, detail: Int) -> ValidationIssue {
    guard case .numberLiteral(let number) = instance, let limit else {
      preconditionFailure("Only numbers can be beyond a limit")
    }
    return Self.issue(with: number, limit: limit.literal)
  }
}

extension Keywords {
  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-multipleof
  package final class MultipleOf: ValidationVocabularyKeyword {
    package static let name = "multipleOf"

    package let value: JSONValue
    package let context: KeywordContext

    /// `nil` if the value isn't a positive number.
    private let divisor: JSONNumberLiteral?

    /// Numbers with a very large exponent can't be divided.
    package var role: KeywordRole { .other(.keywords) }

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.divisor = value.numberLiteral.flatMap { $0 > JSONNumberLiteral(0) ? $0 : nil }
    }

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      guard let divisor else {
        return evaluation.fail(
          self,
          .numericValidationFailure(reason: "'multipleOf' must be a positive number")
        )
      }
      guard case .numberLiteral(let number) = instance else { return .valid }
      do {
        return try number.isMultiple(of: divisor) ? .valid : evaluation.fail(self)
      } catch {
        return evaluation.fail(
          self,
          .numericValidationFailure(reason: "Cannot evaluate 'multipleOf': \(error)")
        )
      }
    }

    func issue(with instance: JSONValue, detail: Int) -> ValidationIssue {
      guard case .numberLiteral(let number) = instance, let divisor else {
        preconditionFailure("Only numbers can have a divisor")
      }
      return .notMultipleOf(number: number, multiple: divisor)
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-maximum
  package final class Maximum: NumericLimitKeyword {
    package static let name = "maximum"

    package let value: JSONValue
    package let context: KeywordContext
    let limit: NumericLimit?

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.limit = NumericLimit(value)
    }

    static func accepts(order: Int) -> Bool { order <= 0 }

    static func issue(with number: JSONNumberLiteral, limit: JSONNumberLiteral) -> ValidationIssue {
      .exceedsMaximum(number: number, maximum: limit)
    }
  }

  package final class ExclusiveMaximum: NumericLimitKeyword {
    package static let name = "exclusiveMaximum"

    package let value: JSONValue
    package let context: KeywordContext
    let limit: NumericLimit?

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.limit = NumericLimit(value)
    }

    static func accepts(order: Int) -> Bool { order < 0 }

    static func issue(with number: JSONNumberLiteral, limit: JSONNumberLiteral) -> ValidationIssue {
      .exceedsExclusiveMaximum(number: number, maximum: limit)
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-minimum
  package final class Minimum: NumericLimitKeyword {
    package static let name = "minimum"

    package let value: JSONValue
    package let context: KeywordContext
    let limit: NumericLimit?

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.limit = NumericLimit(value)
    }

    static func accepts(order: Int) -> Bool { order >= 0 }

    static func issue(with number: JSONNumberLiteral, limit: JSONNumberLiteral) -> ValidationIssue {
      .belowMinimum(number: number, minimum: limit)
    }
  }

  package final class ExclusiveMinimum: NumericLimitKeyword {
    package static let name = "exclusiveMinimum"

    package let value: JSONValue
    package let context: KeywordContext
    let limit: NumericLimit?

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.limit = NumericLimit(value)
    }

    static func accepts(order: Int) -> Bool { order > 0 }

    static func issue(with number: JSONNumberLiteral, limit: JSONNumberLiteral) -> ValidationIssue {
      .belowExclusiveMinimum(number: number, minimum: limit)
    }
  }
}

// MARK: - Counts

/// The value of a keyword that limits a number of things, such as `minLength`.
enum CountLimit {
  case exact(Int)
  /// A nonnegative integer that no count can reach.
  case unreachable(JSONNumberLiteral)
  case invalid

  init(_ value: JSONValue) {
    guard let limit = value.numberLiteral, limit.isInteger, limit >= JSONNumberLiteral(0) else {
      self = .invalid
      return
    }
    self = (try? limit.integerValue()).map(Self.exact) ?? .unreachable(limit)
  }

  var isExact: Bool { if case .exact = self { true } else { false } }
}

/// A keyword that limits a number of things.
protocol CountLimitKeyword: ValidationVocabularyKeyword, InstanceCheck {
  var limit: CountLimit { get }

  /// Whether the limit is the least allowed count rather than the greatest.
  static var isMinimum: Bool { get }
  /// Whether an unusable value is a problem even for instances that the keyword doesn't apply to.
  static var alwaysNeedsValidLimit: Bool { get }

  /// Whether the instance has something that can be counted.
  static func applies(to instance: JSONValue) -> Bool
  /// Whether the instance has no more, or no less, than `limit` of what the keyword counts.
  static func accepts(_ instance: JSONValue, limit: Int) -> Bool
  static func issue(with instance: JSONValue, limit: Int) -> ValidationIssue
}

extension CountLimitKeyword {
  static var alwaysNeedsValidLimit: Bool { true }

  package var role: KeywordRole { limit.isExact ? .check(self) : .other(.keywords) }

  package func accepts(_ instance: JSONValue) -> Bool {
    guard case .exact(let limit) = limit else { return true }
    return Self.accepts(instance, limit: limit)
  }

  package func evaluate(
    _ instance: JSONValue,
    beside siblings: inout SiblingResults,
    in evaluation: inout Evaluation
  ) -> Evaluation.Outcome {
    if case .exact(let limit) = limit {
      return Self.accepts(instance, limit: limit) ? .valid : evaluation.fail(self)
    }
    guard Self.alwaysNeedsValidLimit || Self.applies(to: instance),
      let issue = limit.problem(
        for: Self.name,
        isMinimum: Self.isMinimum,
        applies: Self.applies(to: instance)
      )
    else { return .valid }
    return evaluation.fail(self, issue)
  }

  func issue(with instance: JSONValue, detail: Int) -> ValidationIssue {
    guard case .exact(let limit) = limit else {
      preconditionFailure("Only exact limits can be exceeded")
    }
    return Self.issue(with: instance, limit: limit)
  }
}

extension CountLimit {
  /// Why a limit that isn't exact makes it impossible to evaluate an instance, if it does.
  func problem(for keyword: String, isMinimum: Bool, applies: Bool) -> ValidationIssue? {
    switch self {
    case .unreachable(let limit) where isMinimum && applies:
      // Reporting a representable limit instead would be misleading.
      .numericValidationFailure(
        reason: "'\(keyword)' bound \(limit) is outside the representable range"
      )
    case .invalid:
      .numericValidationFailure(reason: "'\(keyword)' must be a nonnegative integer")
    default: nil
    }
  }
}

// MARK: - Strings

extension Keywords {
  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-maxlength
  package final class MaxLength: CountLimitKeyword {
    package static let name = "maxLength"
    static let isMinimum = false

    package let value: JSONValue
    package let context: KeywordContext
    let limit: CountLimit

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.limit = CountLimit(value)
    }

    static func applies(to instance: JSONValue) -> Bool { instance.string != nil }

    static func accepts(_ instance: JSONValue, limit: Int) -> Bool {
      guard case .string(let string) = instance else { return true }
      return string.hasScalars(atMost: limit)
    }

    static func issue(with instance: JSONValue, limit: Int) -> ValidationIssue {
      .exceedsMaxLength(string: instance.string ?? "", maxLength: limit)
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-minlength
  package final class MinLength: CountLimitKeyword {
    package static let name = "minLength"
    static let isMinimum = true

    package let value: JSONValue
    package let context: KeywordContext
    let limit: CountLimit

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.limit = CountLimit(value)
    }

    static func applies(to instance: JSONValue) -> Bool { instance.string != nil }

    static func accepts(_ instance: JSONValue, limit: Int) -> Bool {
      guard case .string(let string) = instance else { return true }
      return string.hasScalars(atLeast: limit)
    }

    static func issue(with instance: JSONValue, limit: Int) -> ValidationIssue {
      .belowMinLength(string: instance.string ?? "", minLength: limit)
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-pattern
  package final class Pattern: ValidationKeyword {
    package static let name = "pattern"

    package let value: JSONValue
    package let context: KeywordContext

    private let pattern: String?
    /// `nil` if the pattern isn't valid.
    private let compiledPattern: SchemaPattern?

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.pattern = value.string
      self.compiledPattern = pattern.flatMap { try? SchemaPattern($0) }
    }

    package func accepts(_ instance: JSONValue) -> Bool {
      guard case .string(let string) = instance, pattern != nil else { return true }
      // Fail closed: a pattern that can't be compiled can't be satisfied.
      return compiledPattern?.matches(string) ?? false
    }

    func issue(with instance: JSONValue) -> ValidationIssue {
      compiledPattern == nil
        ? .invalidPattern(pattern: pattern ?? "")
        : .patternMismatch(string: instance.string ?? "", pattern: pattern ?? "")
    }
  }

  package final class Format: FormatKeyword, DefinedAnnotatingKeyword {
    package static let name = "format"
    package typealias AnnotationValue = JSONValue

    package let value: JSONValue
    package let context: KeywordContext

    private let validator: (any FormatValidator)?
    private let isCustom: Bool

    package var role: KeywordRole { validator == nil ? .informative : .check(self) }

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.validator = value.string.flatMap { context.context.formatValidators[$0] }
      self.isCustom = validator.map { !DefaultFormatValidators.include($0) } ?? false
    }

    package func accepts(_ instance: JSONValue) -> Bool {
      guard let validator, case .string(let string) = instance else { return true }
      return validator.validate(string)
    }

    func issue(with instance: JSONValue) -> ValidationIssue {
      .invalidFormat(name: value.string ?? "", value: instance.string ?? "")
    }

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      let isAccepted = accepts(instance)
      // A custom validator may have validated something else, which can add anchors to the context.
      if isCustom { evaluation.dynamicScope.refresh(context.context) }
      guard isAccepted else { return evaluation.fail(self) }
      evaluation.annotate(self)
      return .valid
    }
  }
}

extension JSONValue {
  /// The number of elements or members.
  fileprivate var count: Int {
    switch self {
    case .array(let elements): elements.count
    case .object(let members): members.count
    default: 0
    }
  }
}

extension String {
  /// Whether the string has at least a number of Unicode scalars. Each of them takes one to four
  /// bytes, so there is rarely a need to count them.
  fileprivate func hasScalars(atLeast count: Int) -> Bool {
    let size = utf8.count
    if size < count { return false }
    return size / 4 >= count || size - continuationByteCount >= count
  }

  fileprivate func hasScalars(atMost count: Int) -> Bool {
    let size = utf8.count
    return size <= count || size - continuationByteCount <= count
  }

  /// The number of bytes that aren't the first one of a scalar.
  private var continuationByteCount: Int {
    func count(_ bytes: UnsafeBufferPointer<UInt8>) -> Int {
      bytes.reduce(into: 0) { $0 += $1 & 0xC0 == 0x80 ? 1 : 0 }
    }
    if let result = utf8.withContiguousStorageIfAvailable(count) { return result }
    var string = self
    return string.withUTF8(count)
  }
}

// MARK: - Arrays

extension Keywords {
  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-maxitems
  package final class MaxItems: CountLimitKeyword {
    package static let name = "maxItems"
    static let isMinimum = false

    package let value: JSONValue
    package let context: KeywordContext
    let limit: CountLimit

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.limit = CountLimit(value)
    }

    static func applies(to instance: JSONValue) -> Bool { instance.array != nil }

    static func accepts(_ instance: JSONValue, limit: Int) -> Bool {
      guard case .array(let elements) = instance else { return true }
      return elements.count <= limit
    }

    static func issue(with instance: JSONValue, limit: Int) -> ValidationIssue {
      .exceedsMaxItems(count: instance.array?.count ?? 0, maxItems: limit)
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-minitems
  package final class MinItems: CountLimitKeyword {
    package static let name = "minItems"
    static let isMinimum = true

    package let value: JSONValue
    package let context: KeywordContext
    let limit: CountLimit

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.limit = CountLimit(value)
    }

    static func applies(to instance: JSONValue) -> Bool { instance.array != nil }

    static func accepts(_ instance: JSONValue, limit: Int) -> Bool {
      guard case .array(let elements) = instance else { return true }
      return elements.count >= limit
    }

    static func issue(with instance: JSONValue, limit: Int) -> ValidationIssue {
      .belowMinItems(count: instance.array?.count ?? 0, minItems: limit)
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-uniqueitems
  package final class UniqueItems: ValidationKeyword {
    package static let name = "uniqueItems"

    package let value: JSONValue
    package let context: KeywordContext

    /// Comparing the elements takes longer than most other keywords, so it isn't done first.
    package var role: KeywordRole { .other([]) }

    private let uniqueItemsRequired: Bool

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.uniqueItemsRequired = value.boolean ?? false
    }

    package func accepts(_ instance: JSONValue) -> Bool {
      guard uniqueItemsRequired, case .array(let elements) = instance else { return true }
      return !elements.hasDuplicates
    }

    func issue(with instance: JSONValue) -> ValidationIssue { .itemsNotUnique }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-maxcontains
  package final class MaxContains: ValidationVocabularyKeyword {
    package static let name = "maxContains"

    package let value: JSONValue
    package let context: KeywordContext

    private let limit: CountLimit

    package var role: KeywordRole { .other(limit.isExact ? [] : .keywords) }

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.limit = CountLimit(value)
    }

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      // Without a successful `contains` there is nothing to count.
      guard case .array = instance, let matchCount = siblings.matchCount else { return .valid }
      if case .exact(let limit) = limit {
        return matchCount <= limit ? .valid : evaluation.fail(self, detail: matchCount)
      }
      return limit.problem(for: Self.name, isMinimum: false, applies: true)
        .map { evaluation.fail(self, $0) } ?? .valid
    }

    func issue(with instance: JSONValue, detail matchCount: Int) -> ValidationIssue {
      .containsExcessiveMatches(count: matchCount, maxAllowed: value.integer ?? 0)
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-mincontains
  package final class MinContains: ValidationVocabularyKeyword {
    package static let name = "minContains"

    package let value: JSONValue
    package let context: KeywordContext

    private let limit: CountLimit

    package var role: KeywordRole { .other(limit.isExact ? [] : .keywords) }

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.limit = CountLimit(value)
    }

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      // Without a successful `contains` there is nothing to count.
      guard case .array = instance, let matchCount = siblings.matchCount else { return .valid }
      if case .exact(let limit) = limit {
        return matchCount >= limit ? .valid : evaluation.fail(self, detail: matchCount)
      }
      return limit.problem(for: Self.name, isMinimum: true, applies: true)
        .map { evaluation.fail(self, $0) } ?? .valid
    }

    func issue(with instance: JSONValue, detail matchCount: Int) -> ValidationIssue {
      .containsInsufficientMatches(count: matchCount, required: value.integer ?? 0)
    }
  }
}

// MARK: - Objects

extension Keywords {
  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-maxproperties
  package final class MaxProperties: CountLimitKeyword {
    package static let name = "maxProperties"
    static let isMinimum = false
    static let alwaysNeedsValidLimit = false

    package let value: JSONValue
    package let context: KeywordContext
    let limit: CountLimit

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.limit = CountLimit(value)
    }

    static func applies(to instance: JSONValue) -> Bool { instance.object != nil }

    static func accepts(_ instance: JSONValue, limit: Int) -> Bool {
      guard case .object(let members) = instance else { return true }
      return members.count <= limit
    }

    static func issue(with instance: JSONValue, limit: Int) -> ValidationIssue {
      .exceedsMaxProperties(count: instance.object?.count ?? 0, maxProperties: limit)
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-minproperties
  package final class MinProperties: CountLimitKeyword {
    package static let name = "minProperties"
    static let isMinimum = true
    static let alwaysNeedsValidLimit = false

    package let value: JSONValue
    package let context: KeywordContext
    let limit: CountLimit

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.limit = CountLimit(value)
    }

    static func applies(to instance: JSONValue) -> Bool { instance.object != nil }

    static func accepts(_ instance: JSONValue, limit: Int) -> Bool {
      guard case .object(let members) = instance else { return true }
      return members.count >= limit
    }

    static func issue(with instance: JSONValue, limit: Int) -> ValidationIssue {
      .belowMinProperties(count: instance.object?.count ?? 0, minProperties: limit)
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-required
  package final class Required: ValidationVocabularyKeyword, InstanceCheck {
    package static let name = "required"

    package let value: JSONValue
    package let context: KeywordContext

    private let requiredKeys: [JSONKey]
    /// Whether several of the names look the same, in which case only the first one is reported.
    private let hasEquivalentKeys: Bool

    /// The names that `properties` looks for anyway, as in ``SiblingResults/foundProperties``.
    private let declaredKeys: UInt64
    private let otherKeys: [JSONKey]

    package var role: KeywordRole { declaredKeys == 0 ? .check(self) : .other([]) }

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      let names = value.array ?? []
      var keys: [JSONKey] = []
      keys.reserveCapacity(names.count)
      for case .string(let name) in names { keys.append(JSONKey(name)) }
      self.requiredKeys = keys

      var declaredKeys: UInt64 = 0
      self.otherKeys = keys.filter {
        guard let position = context.propertyNames?.position(of: $0), position < 64 else {
          return true
        }
        declaredKeys |= 1 &<< UInt64(position)
        return false
      }
      self.declaredKeys = declaredKeys

      // Names in different positions are different, and ASCII ones don't have other spellings.
      let areDifferent =
        declaredKeys.nonzeroBitCount == keys.count
        && keys.allSatisfy { $0.rawValue.utf8.allSatisfy { $0 < 0x80 } }
      self.hasEquivalentKeys =
        !areDifferent && Set(keys.lazy.map(\.rawValue)).count < keys.count
    }

    package func accepts(_ instance: JSONValue) -> Bool {
      guard case .object(let members) = instance else { return true }
      return members.contains(requiredKeys)
    }

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      guard case .object(let members) = instance else { return .valid }
      if siblings.foundProperties & declaredKeys == declaredKeys, members.contains(otherKeys) {
        return .valid
      }

      if hasEquivalentKeys {
        let missing = requiredKeys.indices.filter { !members.keys.contains(requiredKeys[$0]) }
        return evaluation.fail(
          self,
          missingProperties: missing.map { issue(with: instance, detail: $0) }
        )
      }
      var outcome = Evaluation.Outcome.valid
      for index in requiredKeys.indices where !members.keys.contains(requiredKeys[index]) {
        outcome = evaluation.fail(self, detail: index)
        if evaluation.canStop(afterFailureDespite: []) { break }
      }
      return outcome
    }

    func issue(with instance: JSONValue, detail index: Int) -> ValidationIssue {
      .missingRequiredProperty(key: requiredKeys[index].rawValue)
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-dependentrequired
  package final class DependentRequired: ValidationVocabularyKeyword, InstanceCheck {
    package static let name = "dependentRequired"

    package let value: JSONValue
    package let context: KeywordContext

    package var role: KeywordRole { .check(self) }

    private let dependencies: OrderedDictionary<JSONKey, [JSONKey]>
    /// Whether it is certain that each missing property has a message of its own.
    private let hasDistinctMessages: Bool

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.dependencies = OrderedDictionary(
        uniqueKeysWithValues: value.object?
          .compactMap { (key, value) -> (JSONKey, [JSONKey])? in
            guard let array = value.array?.compactMap({ $0.string.map(JSONKey.init(_:)) }) else {
              return nil
            }
            return (key, array)
          } ?? []
      )
      self.hasDistinctMessages = dependencies.allSatisfy { name, dependentKeys in
        name.isPlain && dependentKeys.allSatisfy(\.isPlain)
          && (dependentKeys.count < 2 || Set(dependentKeys).count == dependentKeys.count)
      }
    }

    package func accepts(_ instance: JSONValue) -> Bool {
      guard case .object(let members) = instance else { return true }
      var search = MemberSearch()
      for index in dependencies.values.indices
      where search.contains(dependencies.keys[index], in: members) {
        guard members.contains(dependencies.values[index]) else { return false }
      }
      return true
    }

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      guard case .object(let object) = instance, !accepts(instance) else { return .valid }

      var issues: [ValidationIssue] = []
      for (key, dependentKeys) in dependencies where object.keys.contains(key) {
        for requiredKey in dependentKeys where !object.keys.contains(requiredKey) {
          issues.append(
            .missingDependentProperty(key: requiredKey.rawValue, dependentOn: key.rawValue)
          )
        }
      }
      guard hasDistinctMessages else { return evaluation.fail(self, missingProperties: issues) }
      for issue in issues { _ = evaluation.fail(self, issue) }
      return .invalid
    }
  }
}

extension JSONKey {
  /// Whether the name has no other spelling, and no quote that makes it look like it ends earlier.
  fileprivate var isPlain: Bool {
    rawValue.utf8.allSatisfy { $0 < 0x80 && $0 != UInt8(ascii: "'") }
  }
}

/// Looks for members by name, which takes less time in the order that an object has them.
private struct MemberSearch {
  /// The position after the last member that was found.
  private var nextPosition = 0

  @inline(__always)
  mutating func contains(_ name: JSONKey, in members: JSONValue.Object) -> Bool {
    if nextPosition < members.count, members.keys[nextPosition] == name {
      nextPosition += 1
      return true
    }
    guard let position = members.index(forKey: name) else { return false }
    nextPosition = position + 1
    return true
  }
}

extension JSONValue.Object {
  /// Whether there is a member with each of the names.
  fileprivate func contains(_ names: [JSONKey]) -> Bool {
    var search = MemberSearch()
    for index in names.indices where !search.contains(names[index], in: self) { return false }
    return true
  }
}

extension Evaluation {
  /// Records a separate failure for each missing property.
  fileprivate mutating func fail(
    _ keyword: any FailureSource,
    missingProperties issues: [ValidationIssue]
  ) -> Outcome {
    guard issues.count > 1 else {
      return issues.first.map { fail(keyword, $0) } ?? .valid
    }
    // A schema may list a name twice.
    var messages: Set<String> = []
    for issue in issues where messages.insert(issue.description).inserted {
      _ = fail(keyword, issue)
    }
    return .invalid
  }
}
