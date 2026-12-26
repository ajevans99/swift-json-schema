import OrderedCollections

/// A keyword that checks the instance on its own.
protocol AssertionKeyword: EvaluatedKeyword, FailureSource {
  /// Returns what is wrong with the instance, if anything.
  func issue(with instance: JSONValue) -> ValidationIssue?
}

extension AssertionKeyword {
  package func evaluate(
    _ instance: JSONValue,
    beside siblings: inout SiblingResults,
    in evaluation: inout Evaluation
  ) -> Evaluation.Outcome {
    guard let issue = issue(with: instance) else { return .valid }
    return evaluation.fail(self, issue)
  }
}

protocol ValidationVocabularyKeyword: EvaluatedKeyword, FailureSource {}

extension ValidationVocabularyKeyword {
  package static var vocabulary: String {
    "https://json-schema.org/draft/2020-12/vocab/validation"
  }
}

protocol ValidationKeyword: ValidationVocabularyKeyword, AssertionKeyword {}

/// The value of a keyword that limits a number of things, such as `minLength`.
enum CountBound {
  case exact(Int)
  /// A nonnegative integer that no count can reach.
  case unreachable(JSONNumberLiteral)
  case invalid

  init(_ value: JSONValue) {
    guard let bound = value.numberLiteral, bound.isInteger, bound >= JSONNumberLiteral(0) else {
      self = .invalid
      return
    }
    self = (try? bound.integerValue()).map(Self.exact) ?? .unreachable(bound)
  }

  /// Checks the least allowed count and describes a violation with `issue`.
  func issue(
    minimumOf count: @autoclosure () -> Int,
    for keyword: String,
    _ issue: (_ count: Int, _ bound: Int) -> ValidationIssue
  ) -> ValidationIssue? {
    switch self {
    case .exact(let bound):
      let count = count()
      return count < bound ? issue(count, bound) : nil
    case .unreachable(let bound):
      // Reporting a representable bound instead would be misleading.
      return .numericValidationFailure(
        reason: "'\(keyword)' bound \(bound) is outside the representable range"
      )
    case .invalid:
      return invalidBound(for: keyword)
    }
  }

  /// Checks the greatest allowed count and describes a violation with `issue`.
  func issue(
    maximumOf count: @autoclosure () -> Int,
    for keyword: String,
    _ issue: (_ count: Int, _ bound: Int) -> ValidationIssue
  ) -> ValidationIssue? {
    switch self {
    case .exact(let bound):
      let count = count()
      return count > bound ? issue(count, bound) : nil
    case .unreachable:
      return nil
    case .invalid:
      return invalidBound(for: keyword)
    }
  }

  /// The issue to report for every instance, if the bound is unusable.
  func invalidBound(for keyword: String) -> ValidationIssue? {
    guard case .invalid = self else { return nil }
    return .numericValidationFailure(reason: "'\(keyword)' must be a nonnegative integer")
  }
}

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

    private let allowedPrimitives: [JSONType]

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context

      self.allowedPrimitives =
        switch value {
        case .array(let allowedTypes):
          allowedTypes
            .compactMap {
              if case .string(let string) = $0 {
                return string
              }
              return nil
            }
            .compactMap { JSONType(rawValue: $0) }
        case .string(let allowedType):
          JSONType(rawValue: allowedType).map { [$0] } ?? []
        default:
          []
        }
    }

    func issue(with instance: JSONValue) -> ValidationIssue? {
      let instanceType = instance.primitive
      let isValid = allowedPrimitives.contains { $0.matches(instanceType: instanceType) }
      return isValid ? nil : .typeMismatch(expected: allowedPrimitives, actual: instanceType)
    }
  }

  package final class Enum: ValidationKeyword {
    package static let name = "enum"

    package let value: JSONValue
    package let context: KeywordContext

    private let enumCases: [JSONValue]
    private let indexedCases: Set<JSONValue>?

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.enumCases = value.array ?? []
      // Keep small domains allocation-free; amortize the index over repeated validations.
      self.indexedCases = enumCases.count >= 32 ? Set(enumCases) : nil
    }

    func issue(with instance: JSONValue) -> ValidationIssue? {
      let isValid: Bool
      if let indexedCases {
        isValid = enumCases.first == instance || indexedCases.contains(instance)
      } else {
        isValid = enumCases.contains(instance)
      }
      return isValid ? nil : .notEnumCase(value: instance, allowedValues: enumCases)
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

    func issue(with instance: JSONValue) -> ValidationIssue? {
      instance == value ? nil : .constantMismatch(expected: value, actual: instance)
    }
  }
}

// MARK: - Numbers

extension Keywords {
  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-multipleof
  package final class MultipleOf: ValidationKeyword {
    package static let name = "multipleOf"

    package let value: JSONValue
    package let context: KeywordContext

    private let divisor: JSONNumberLiteral?

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context

      divisor = value.numberLiteral
    }

    func issue(with instance: JSONValue) -> ValidationIssue? {
      guard let divisor, divisor > JSONNumberLiteral(0) else {
        return .numericValidationFailure(reason: "'multipleOf' must be a positive number")
      }
      guard case .numberLiteral(let number) = instance else { return nil }
      do {
        return try number.isMultiple(of: divisor)
          ? nil : .notMultipleOf(number: number, multiple: divisor)
      } catch {
        return .numericValidationFailure(reason: "Cannot evaluate 'multipleOf': \(error)")
      }
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-maximum
  package final class Maximum: ValidationKeyword {
    package static let name = "maximum"

    package let value: JSONValue
    package let context: KeywordContext

    private let bound: (literal: JSONNumberLiteral, comparable: ComparableNumber)?

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.bound = value.numberLiteral.map { ($0, ComparableNumber($0)) }
    }

    func issue(with instance: JSONValue) -> ValidationIssue? {
      guard let bound else {
        return .numericValidationFailure(reason: "'maximum' must be a number")
      }
      guard case .numberLiteral(let number) = instance,
        ComparableNumber(number) > bound.comparable
      else { return nil }
      return .exceedsMaximum(number: number, maximum: bound.literal)
    }
  }

  package final class ExclusiveMaximum: ValidationKeyword {
    package static let name = "exclusiveMaximum"

    package let value: JSONValue
    package let context: KeywordContext

    private let bound: (literal: JSONNumberLiteral, comparable: ComparableNumber)?

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.bound = value.numberLiteral.map { ($0, ComparableNumber($0)) }
    }

    func issue(with instance: JSONValue) -> ValidationIssue? {
      guard let bound else {
        return .numericValidationFailure(reason: "'exclusiveMaximum' must be a number")
      }
      guard case .numberLiteral(let number) = instance,
        ComparableNumber(number) >= bound.comparable
      else { return nil }
      return .exceedsExclusiveMaximum(number: number, maximum: bound.literal)
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-minimum
  package final class Minimum: ValidationKeyword {
    package static let name = "minimum"

    package let value: JSONValue
    package let context: KeywordContext

    private let bound: (literal: JSONNumberLiteral, comparable: ComparableNumber)?

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.bound = value.numberLiteral.map { ($0, ComparableNumber($0)) }
    }

    func issue(with instance: JSONValue) -> ValidationIssue? {
      guard let bound else {
        return .numericValidationFailure(reason: "'minimum' must be a number")
      }
      guard case .numberLiteral(let number) = instance,
        ComparableNumber(number) < bound.comparable
      else { return nil }
      return .belowMinimum(number: number, minimum: bound.literal)
    }
  }

  package final class ExclusiveMinimum: ValidationKeyword {
    package static let name = "exclusiveMinimum"

    package let value: JSONValue
    package let context: KeywordContext

    private let bound: (literal: JSONNumberLiteral, comparable: ComparableNumber)?

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.bound = value.numberLiteral.map { ($0, ComparableNumber($0)) }
    }

    func issue(with instance: JSONValue) -> ValidationIssue? {
      guard let bound else {
        return .numericValidationFailure(reason: "'exclusiveMinimum' must be a number")
      }
      guard case .numberLiteral(let number) = instance,
        ComparableNumber(number) <= bound.comparable
      else { return nil }
      return .belowExclusiveMinimum(number: number, minimum: bound.literal)
    }
  }
}

// MARK: - Strings

extension Keywords {
  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-maxlength
  package final class MaxLength: ValidationKeyword {
    package static let name = "maxLength"

    package let value: JSONValue
    package let context: KeywordContext

    private let bound: CountBound

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.bound = CountBound(value)
    }

    func issue(with instance: JSONValue) -> ValidationIssue? {
      guard case .string(let string) = instance else {
        return bound.invalidBound(for: Self.name)
      }
      return bound.issue(maximumOf: string.unicodeScalars.count, for: Self.name) {
        .exceedsMaxLength(string: string, maxLength: $1)
      }
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-minlength
  package final class MinLength: ValidationKeyword {
    package static let name = "minLength"

    package let value: JSONValue
    package let context: KeywordContext

    private let bound: CountBound

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.bound = CountBound(value)
    }

    func issue(with instance: JSONValue) -> ValidationIssue? {
      guard case .string(let string) = instance else {
        return bound.invalidBound(for: Self.name)
      }
      return bound.issue(minimumOf: string.unicodeScalars.count, for: Self.name) {
        .belowMinLength(string: string, minLength: $1)
      }
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-pattern
  package final class Pattern: ValidationKeyword {
    package static let name = "pattern"

    package let value: JSONValue
    package let context: KeywordContext

    nonisolated(unsafe)
      private let regex: Regex<AnyRegexOutput>?
    private let isUncompilable: Bool

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context

      if let patternString = value.string {
        self.regex = try? compileSchemaRegex(patternString)
        self.isUncompilable = regex == nil
      } else {
        self.regex = nil
        self.isUncompilable = false
      }
    }

    func issue(with instance: JSONValue) -> ValidationIssue? {
      guard case .string(let string) = instance else { return nil }
      // Fail closed: a pattern that can't be compiled can't be satisfied.
      if isUncompilable {
        return .invalidPattern(pattern: value.string ?? "")
      }
      guard let regex, string.firstMatch(of: regex) == nil else { return nil }
      return .patternMismatch(string: string, pattern: value.string ?? "")
    }
  }

  package final class Format: FormatKeyword, AnnotationProducingKeyword, AnnotatingKeyword {
    package static let name = "format"
    package typealias AnnotationValue = JSONValue

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }

    func issue(with instance: JSONValue) -> ValidationIssue? {
      guard
        case .string(let name) = value,
        case .string(let string) = instance,
        let validator = context.context.formatValidators[name],
        !validator.validate(string)
      else { return nil }
      return .invalidFormat(name: name, value: string)
    }

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      if let issue = issue(with: instance) { return evaluation.fail(self, issue) }
      evaluation.annotate(self)
      return .valid
    }
  }
}

// MARK: - Arrays

extension Keywords {
  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-maxitems
  package final class MaxItems: ValidationKeyword {
    package static let name = "maxItems"

    package let value: JSONValue
    package let context: KeywordContext

    private let bound: CountBound

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.bound = CountBound(value)
    }

    func issue(with instance: JSONValue) -> ValidationIssue? {
      guard case .array(let array) = instance else {
        return bound.invalidBound(for: Self.name)
      }
      return bound.issue(maximumOf: array.count, for: Self.name) {
        .exceedsMaxItems(count: $0, maxItems: $1)
      }
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-minitems
  package final class MinItems: ValidationKeyword {
    package static let name = "minItems"

    package let value: JSONValue
    package let context: KeywordContext

    private let bound: CountBound

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.bound = CountBound(value)
    }

    func issue(with instance: JSONValue) -> ValidationIssue? {
      guard case .array(let array) = instance else {
        return bound.invalidBound(for: Self.name)
      }
      return bound.issue(minimumOf: array.count, for: Self.name) {
        .belowMinItems(count: $0, minItems: $1)
      }
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-uniqueitems
  package final class UniqueItems: ValidationKeyword {
    package static let name = "uniqueItems"

    package let value: JSONValue
    package let context: KeywordContext

    private let uniqueItemsRequired: Bool

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.uniqueItemsRequired = value.boolean ?? false
    }

    func issue(with instance: JSONValue) -> ValidationIssue? {
      guard uniqueItemsRequired, case .array(let array) = instance else { return nil }
      return Set(array).count == array.count ? nil : .itemsNotUnique
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-maxcontains
  package final class MaxContains: ValidationVocabularyKeyword {
    package static let name = "maxContains"

    package let value: JSONValue
    package let context: KeywordContext

    private let bound: CountBound

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.bound = CountBound(value)
    }

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      // Without a successful `contains` there is nothing to count.
      guard case .array = instance, let matchCount = siblings.matchCount else { return .valid }
      let issue = bound.issue(maximumOf: matchCount, for: Self.name) {
        .containsExcessiveMatches(count: $0, maxAllowed: $1)
      }
      return issue.map { evaluation.fail(self, $0) } ?? .valid
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-mincontains
  package final class MinContains: ValidationVocabularyKeyword {
    package static let name = "minContains"

    package let value: JSONValue
    package let context: KeywordContext

    private let bound: CountBound

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.bound = CountBound(value)
    }

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      // Without a successful `contains` there is nothing to count.
      guard case .array = instance, let matchCount = siblings.matchCount else { return .valid }
      let issue = bound.issue(minimumOf: matchCount, for: Self.name) {
        .containsInsufficientMatches(count: $0, required: $1)
      }
      return issue.map { evaluation.fail(self, $0) } ?? .valid
    }
  }
}

// MARK: - Objects

extension Keywords {
  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-maxproperties
  package final class MaxProperties: ValidationKeyword {
    package static let name = "maxProperties"

    package let value: JSONValue
    package let context: KeywordContext

    private let bound: CountBound

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.bound = CountBound(value)
    }

    func issue(with instance: JSONValue) -> ValidationIssue? {
      guard case .object(let object) = instance else { return nil }
      return bound.issue(maximumOf: object.count, for: Self.name) {
        .exceedsMaxProperties(count: $0, maxProperties: $1)
      }
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-minproperties
  package final class MinProperties: ValidationKeyword {
    package static let name = "minProperties"

    package let value: JSONValue
    package let context: KeywordContext

    private let bound: CountBound

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.bound = CountBound(value)
    }

    func issue(with instance: JSONValue) -> ValidationIssue? {
      guard case .object(let object) = instance else { return nil }
      return bound.issue(minimumOf: object.count, for: Self.name) {
        .belowMinProperties(count: $0, minProperties: $1)
      }
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-required
  package final class Required: ValidationVocabularyKeyword {
    package static let name = "required"

    package let value: JSONValue
    package let context: KeywordContext

    private let requiredKeys: [JSONKey]

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.requiredKeys = value.array?.compactMap { $0.string.map(JSONKey.init(_:)) } ?? []
    }

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      guard case .object(let object) = instance else { return .valid }

      var issues: [ValidationIssue] = []
      for key in requiredKeys where !object.keys.contains(key) {
        issues.append(.missingRequiredProperty(key: key.rawValue))
      }
      return evaluation.fail(self, missingProperties: issues)
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-dependentrequired
  package final class DependentRequired: ValidationVocabularyKeyword {
    package static let name = "dependentRequired"

    package let value: JSONValue
    package let context: KeywordContext

    private let dependencies: OrderedDictionary<JSONKey, [JSONKey]>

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
    }

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      guard case .object(let object) = instance else { return .valid }

      var issues: [ValidationIssue] = []
      for (key, dependentKeys) in dependencies where object.keys.contains(key) {
        for requiredKey in dependentKeys where !object.keys.contains(requiredKey) {
          issues.append(
            .missingDependentProperty(key: requiredKey.rawValue, dependentOn: key.rawValue)
          )
        }
      }
      return evaluation.fail(self, missingProperties: issues)
    }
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
