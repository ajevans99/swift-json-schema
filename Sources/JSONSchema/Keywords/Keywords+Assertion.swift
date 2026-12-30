import OrderedCollections

package protocol AssertionKeyword: Keyword {
  func validate(
    _ input: JSONValue,
    at location: JSONPointer,
    using annotations: AnnotationContainer
  ) throws(ValidationIssue)
}

protocol ValidationKeyword: AssertionKeyword {}

extension ValidationKeyword {
  package static var vocabulary: String {
    "https://json-schema.org/draft/2020-12/vocab/validation"
  }

  func requirePreparedCount(_ count: PreparedCount?) throws(ValidationIssue) -> PreparedCount {
    guard let count else {
      throw .numericValidationFailure(reason: "'\(Self.name)' must be a nonnegative integer")
    }
    return count
  }

  func countBound() throws(ValidationIssue) -> JSONNumberLiteral {
    guard let bound = value.numberLiteral, bound.isInteger, bound >= JSONNumberLiteral(0) else {
      throw .numericValidationFailure(reason: "'\(Self.name)' must be a nonnegative integer")
    }
    return bound
  }
}

extension JSONNumberLiteral {
  /// Narrows a validated count or length bound to `Int` so a failure can report it.
  ///
  /// Bound comparisons use the full-precision literal, so narrowing here only affects how an
  /// already-determined failure is described. A bound outside `Int`'s range is reported as a
  /// numeric validation failure rather than clamped to a misleading value.
  func intBound(for keyword: String) throws(ValidationIssue) -> Int {
    guard let bound = try? integerValue() else {
      throw .numericValidationFailure(
        reason: "'\(keyword)' bound \(self) is outside the representable range"
      )
    }
    return bound
  }
}

protocol FormatKeyword: AssertionKeyword {}

extension FormatKeyword {
  package static var vocabulary: String {
    "https://json-schema.org/draft/2020-12/vocab/format-annotation"
  }
}

extension Keywords {
  package struct TypeKeyword: PreparedAssertionKeyword {
    package static let name = "type"

    package let value: JSONValue
    package let context: KeywordContext

    private let allowedPrimitives: [JSONType]

    private var assertion: PreparedAssertion { .types(allowedPrimitives) }

    var decisionAssertion: PreparedAssertion? {
      let expected = value.array?.count ?? 1
      return expected > 0 && allowedPrimitives.count == expected ? assertion : nil
    }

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

    package func validate(
      _ input: JSONValue,
      at location: JSONPointer,
      using annotations: AnnotationContainer
    ) throws(ValidationIssue) {
      if !assertion.accepts(input) {
        throw ValidationIssue.typeMismatch(expected: allowedPrimitives, actual: input.primitive)
      }
    }
  }

  package struct Enum: PreparedAssertionKeyword {
    package static let name = "enum"

    package let value: JSONValue
    package let context: KeywordContext

    private let enumCases: [JSONValue]
    private let indexedCases: Set<JSONValue>?

    private var assertion: PreparedAssertion { .enumeration(enumCases, index: indexedCases) }

    var decisionAssertion: PreparedAssertion? { enumCases.isEmpty ? nil : assertion }

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.enumCases = value.array ?? []
      // Keep small domains allocation-free; amortize the index over repeated validations.
      self.indexedCases = enumCases.count >= 32 ? Set(enumCases) : nil
    }

    package func validate(
      _ input: JSONValue,
      at location: JSONPointer,
      using annotations: AnnotationContainer
    ) throws(ValidationIssue) {
      if !assertion.accepts(input) {
        throw ValidationIssue.notEnumCase(value: input, allowedValues: enumCases)
      }
    }
  }

  package struct Constant: PreparedAssertionKeyword {
    package static let name = "const"

    package let value: JSONValue
    package let context: KeywordContext

    var decisionAssertion: PreparedAssertion? { .constant(value) }

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }

    package func validate(
      _ input: JSONValue,
      at location: JSONPointer,
      using annotations: AnnotationContainer
    ) throws(ValidationIssue) {
      if !PreparedAssertion.constant(value).accepts(input) {
        throw ValidationIssue.constantMismatch(expected: value, actual: input)
      }
    }
  }
}

// MARK: - Numbers

extension Keywords {
  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-multipleof
  package struct MultipleOf: ValidationKeyword {
    package static let name = "multipleOf"

    package let value: JSONValue
    package let context: KeywordContext

    private let divisor: JSONNumberLiteral?

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context

      divisor = value.numberLiteral
    }

    package func validate(
      _ input: JSONValue,
      at location: JSONPointer,
      using annotations: AnnotationContainer
    ) throws(ValidationIssue) {
      guard let divisor, divisor > JSONNumberLiteral(0) else {
        throw .numericValidationFailure(reason: "'multipleOf' must be a positive number")
      }
      guard let number = input.numberLiteral else { return }
      let isMultiple: Bool
      do {
        isMultiple = try number.isMultiple(of: divisor)
      } catch {
        throw .numericValidationFailure(reason: "Cannot evaluate 'multipleOf': \(error)")
      }
      if !isMultiple {
        throw .notMultipleOf(number: number, multiple: divisor)
      }
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-maximum
  package struct Maximum: PreparedAssertionKeyword {
    package static let name = "maximum"

    package let value: JSONValue
    package let context: KeywordContext

    private let maxValue: NumberBound?

    var decisionAssertion: PreparedAssertion? {
      maxValue.map { .maximum($0, exclusive: false) }
    }

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.maxValue = value.numberLiteral.map(NumberBound.init)
    }

    package func validate(
      _ input: JSONValue,
      at location: JSONPointer,
      using annotations: AnnotationContainer
    ) throws(ValidationIssue) {
      guard let maxValue else {
        throw .numericValidationFailure(reason: "'maximum' must be a number")
      }
      if !PreparedAssertion.maximum(maxValue, exclusive: false).accepts(input),
        let number = input.numberLiteral
      {
        throw ValidationIssue.exceedsMaximum(number: number, maximum: maxValue.literal)
      }
    }
  }

  package struct ExclusiveMaximum: PreparedAssertionKeyword {
    package static let name = "exclusiveMaximum"

    package let value: JSONValue
    package let context: KeywordContext

    private let exclusiveMaxValue: NumberBound?

    var decisionAssertion: PreparedAssertion? {
      exclusiveMaxValue.map { .maximum($0, exclusive: true) }
    }

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.exclusiveMaxValue = value.numberLiteral.map(NumberBound.init)
    }

    package func validate(
      _ input: JSONValue,
      at location: JSONPointer,
      using annotations: AnnotationContainer
    ) throws(ValidationIssue) {
      guard let exclusiveMaxValue else {
        throw .numericValidationFailure(reason: "'exclusiveMaximum' must be a number")
      }
      if !PreparedAssertion.maximum(exclusiveMaxValue, exclusive: true).accepts(input),
        let number = input.numberLiteral
      {
        throw ValidationIssue.exceedsExclusiveMaximum(
          number: number,
          maximum: exclusiveMaxValue.literal
        )
      }
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-minimum
  package struct Minimum: PreparedAssertionKeyword {
    package static let name = "minimum"

    package let value: JSONValue
    package let context: KeywordContext

    private let minValue: NumberBound?

    var decisionAssertion: PreparedAssertion? {
      minValue.map { .minimum($0, exclusive: false) }
    }

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.minValue = value.numberLiteral.map(NumberBound.init)
    }

    package func validate(
      _ input: JSONValue,
      at location: JSONPointer,
      using annotations: AnnotationContainer
    ) throws(ValidationIssue) {
      guard let minValue else {
        throw .numericValidationFailure(reason: "'minimum' must be a number")
      }
      if !PreparedAssertion.minimum(minValue, exclusive: false).accepts(input),
        let number = input.numberLiteral
      {
        throw ValidationIssue.belowMinimum(number: number, minimum: minValue.literal)
      }
    }
  }

  package struct ExclusiveMinimum: PreparedAssertionKeyword {
    package static let name = "exclusiveMinimum"

    package let value: JSONValue
    package let context: KeywordContext

    private let exclusiveMinValue: NumberBound?

    var decisionAssertion: PreparedAssertion? {
      exclusiveMinValue.map { .minimum($0, exclusive: true) }
    }

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.exclusiveMinValue = value.numberLiteral.map(NumberBound.init)
    }

    package func validate(
      _ input: JSONValue,
      at location: JSONPointer,
      using annotations: AnnotationContainer
    ) throws(ValidationIssue) {
      guard let exclusiveMinValue else {
        throw .numericValidationFailure(reason: "'exclusiveMinimum' must be a number")
      }
      if !PreparedAssertion.minimum(exclusiveMinValue, exclusive: true).accepts(input),
        let number = input.numberLiteral
      {
        throw ValidationIssue.belowExclusiveMinimum(
          number: number,
          minimum: exclusiveMinValue.literal
        )
      }
    }
  }
}

// MARK: - Strings

extension Keywords {
  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-maxlength
  package struct MaxLength: PreparedAssertionKeyword {
    package static let name = "maxLength"

    package let value: JSONValue
    package let context: KeywordContext
    private let preparedCount: PreparedCount?

    var decisionAssertion: PreparedAssertion? { preparedCount?.decisionAssertion }

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.preparedCount = PreparedCount(value: value, target: .stringLength, minimum: false)
    }

    package func validate(
      _ input: JSONValue,
      at location: JSONPointer,
      using annotations: AnnotationContainer
    ) throws(ValidationIssue) {
      let count = try requirePreparedCount(preparedCount)
      if let string = input.string, !count.accepts(string.unicodeScalars.count) {
        throw ValidationIssue.exceedsMaxLength(
          string: string,
          maxLength: try count.bound.intBound(for: Self.name)
        )
      }
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-minlength
  package struct MinLength: PreparedAssertionKeyword {
    package static let name = "minLength"

    package let value: JSONValue
    package let context: KeywordContext
    private let preparedCount: PreparedCount?

    var decisionAssertion: PreparedAssertion? { preparedCount?.decisionAssertion }

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.preparedCount = PreparedCount(value: value, target: .stringLength, minimum: true)
    }

    package func validate(
      _ input: JSONValue,
      at location: JSONPointer,
      using annotations: AnnotationContainer
    ) throws(ValidationIssue) {
      let count = try requirePreparedCount(preparedCount)
      if let string = input.string, !count.accepts(string.unicodeScalars.count) {
        throw ValidationIssue.belowMinLength(
          string: string,
          minLength: try count.bound.intBound(for: Self.name)
        )
      }
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-pattern
  package struct Pattern: ValidationKeyword {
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

    package func validate(
      _ input: JSONValue,
      at location: JSONPointer,
      using annotations: AnnotationContainer
    ) throws(ValidationIssue) {
      guard let string = input.string else { return }
      // Fail closed: a pattern that can't be compiled can't be satisfied.
      if isUncompilable {
        throw ValidationIssue.invalidPattern(pattern: value.string ?? "")
      }
      if let regex = regex {
        if string.firstMatch(of: regex) == nil {
          throw ValidationIssue.patternMismatch(string: string, pattern: value.string ?? "")
        }
      }
    }
  }

  package struct Format: FormatKeyword, AnnotationProducingKeyword {
    package static let name = "format"
    package typealias AnnotationValue = JSONValue

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }

    package func validate(
      _ input: JSONValue,
      at location: JSONPointer,
      using annotations: AnnotationContainer
    ) throws(ValidationIssue) {
      guard
        let formatName = value.string,
        let string = input.string,
        let validator = context.context.formatValidators[formatName]
      else { return }

      if !validator.validate(string) {
        throw ValidationIssue.invalidFormat(name: formatName, value: string)
      }
    }
  }
}

// MARK: - Arrays

extension Keywords {
  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-maxitems
  package struct MaxItems: PreparedAssertionKeyword {
    package static let name = "maxItems"

    package let value: JSONValue
    package let context: KeywordContext
    private let preparedCount: PreparedCount?

    var decisionAssertion: PreparedAssertion? { preparedCount?.decisionAssertion }

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.preparedCount = PreparedCount(value: value, target: .itemCount, minimum: false)
    }

    package func validate(
      _ input: JSONValue,
      at location: JSONPointer,
      using annotations: AnnotationContainer
    ) throws(ValidationIssue) {
      let count = try requirePreparedCount(preparedCount)
      if let array = input.array, !count.accepts(array.count) {
        throw ValidationIssue.exceedsMaxItems(
          count: array.count,
          maxItems: try count.bound.intBound(for: Self.name)
        )
      }
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-minitems
  package struct MinItems: PreparedAssertionKeyword {
    package static let name = "minItems"

    package let value: JSONValue
    package let context: KeywordContext
    private let preparedCount: PreparedCount?

    var decisionAssertion: PreparedAssertion? { preparedCount?.decisionAssertion }

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.preparedCount = PreparedCount(value: value, target: .itemCount, minimum: true)
    }

    package func validate(
      _ input: JSONValue,
      at location: JSONPointer,
      using annotations: AnnotationContainer
    ) throws(ValidationIssue) {
      let count = try requirePreparedCount(preparedCount)
      if let array = input.array, !count.accepts(array.count) {
        throw ValidationIssue.belowMinItems(
          count: array.count,
          minItems: try count.bound.intBound(for: Self.name)
        )
      }
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-uniqueitems
  package struct UniqueItems: PreparedAssertionKeyword {
    package static let name = "uniqueItems"

    package let value: JSONValue
    package let context: KeywordContext

    private let uniqueItemsRequired: Bool

    var decisionAssertion: PreparedAssertion? {
      value.boolean.map(PreparedAssertion.uniqueItems)
    }

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.uniqueItemsRequired = value.boolean ?? false
    }

    package func validate(
      _ input: JSONValue,
      at location: JSONPointer,
      using annotations: AnnotationContainer
    ) throws(ValidationIssue) {
      if !PreparedAssertion.uniqueItems(uniqueItemsRequired).accepts(input) {
        throw ValidationIssue.itemsNotUnique
      }
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-maxcontains
  package struct MaxContains: ValidationKeyword {
    package static let name = "maxContains"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }

    package func validate(
      _ input: JSONValue,
      at location: JSONPointer,
      using annotations: AnnotationContainer
    ) throws(ValidationIssue) {
      guard let array = input.array else { return }

      guard
        let containsAnnotation = annotations.annotation(
          for: Contains.self,
          at: location,
          adjacentTo: context
        )
      else {
        return
      }

      let maxContains = try countBound()
      switch containsAnnotation.value {
      case .everyIndex:
        if JSONNumberLiteral(array.count) > maxContains {
          throw ValidationIssue.containsExcessiveMatches(
            count: array.count,
            maxAllowed: try maxContains.intBound(for: Self.name)
          )
        }
      case .indicies(let indicies):
        if JSONNumberLiteral(indicies.count) > maxContains {
          throw ValidationIssue.containsExcessiveMatches(
            count: indicies.count,
            maxAllowed: try maxContains.intBound(for: Self.name)
          )
        }
      }
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-mincontains
  package struct MinContains: ValidationKeyword {
    package static let name = "minContains"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }

    package func validate(
      _ input: JSONValue,
      at location: JSONPointer,
      using annotations: AnnotationContainer
    ) throws(ValidationIssue) {
      guard let array = input.array else { return }

      guard
        let containsAnnotation = annotations.annotation(
          for: Contains.self,
          at: location,
          adjacentTo: context
        )
      else {
        return
      }

      let minContains = try countBound()
      switch containsAnnotation.value {
      case .everyIndex:
        if JSONNumberLiteral(array.count) < minContains {
          throw ValidationIssue.containsInsufficientMatches(
            count: array.count,
            required: try minContains.intBound(for: Self.name)
          )
        }
      case .indicies(let indicies):
        if JSONNumberLiteral(indicies.count) < minContains {
          throw ValidationIssue.containsInsufficientMatches(
            count: indicies.count,
            required: try minContains.intBound(for: Self.name)
          )
        }
      }
    }
  }
}

// MARK: - Objects

extension Keywords {
  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-maxproperties
  package struct MaxProperties: PreparedAssertionKeyword {
    package static let name = "maxProperties"

    package let value: JSONValue
    package let context: KeywordContext
    private let preparedCount: PreparedCount?

    var decisionAssertion: PreparedAssertion? { preparedCount?.decisionAssertion }

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.preparedCount = PreparedCount(value: value, target: .propertyCount, minimum: false)
    }

    package func validate(
      _ input: JSONValue,
      at location: JSONPointer,
      using annotations: AnnotationContainer
    ) throws(ValidationIssue) {
      guard let object = input.object else { return }

      let count = try requirePreparedCount(preparedCount)
      if !count.accepts(object.count) {
        throw ValidationIssue.exceedsMaxProperties(
          count: object.count,
          maxProperties: try count.bound.intBound(for: Self.name)
        )
      }
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-minproperties
  package struct MinProperties: PreparedAssertionKeyword {
    package static let name = "minProperties"

    package let value: JSONValue
    package let context: KeywordContext
    private let preparedCount: PreparedCount?

    var decisionAssertion: PreparedAssertion? { preparedCount?.decisionAssertion }

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.preparedCount = PreparedCount(value: value, target: .propertyCount, minimum: true)
    }

    package func validate(
      _ input: JSONValue,
      at location: JSONPointer,
      using annotations: AnnotationContainer
    ) throws(ValidationIssue) {
      guard let object = input.object else { return }

      let count = try requirePreparedCount(preparedCount)
      if !count.accepts(object.count) {
        throw ValidationIssue.belowMinProperties(
          count: object.count,
          minProperties: try count.bound.intBound(for: Self.name)
        )
      }
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-required
  package struct Required: PreparedAssertionKeyword {
    package static let name = "required"

    package let value: JSONValue
    package let context: KeywordContext

    private let requiredKeys: [JSONKey]

    private var assertion: PreparedAssertion { .required(requiredKeys) }

    var decisionAssertion: PreparedAssertion? {
      guard value.array?.count == requiredKeys.count else { return nil }
      return assertion
    }

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.requiredKeys = value.array?.compactMap { $0.string.map(JSONKey.init(_:)) } ?? []
    }

    package func validate(
      _ input: JSONValue,
      at location: JSONPointer,
      using annotations: AnnotationContainer
    ) throws(ValidationIssue) {
      guard let object = input.object, !assertion.accepts(input) else { return }

      var issues: [ValidationIssue] = []
      for key in requiredKeys where object[key] == nil {
        issues.append(.missingRequiredProperty(key: key.rawValue))
      }
      try throwMissingProperties(issues, at: location)
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-validation#name-dependentrequired
  package struct DependentRequired: ValidationKeyword {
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

    package func validate(
      _ input: JSONValue,
      at location: JSONPointer,
      using annotations: AnnotationContainer
    ) throws(ValidationIssue) {
      guard let object = input.object else { return }

      var issues: [ValidationIssue] = []
      for (key, dependentKeys) in dependencies where object.keys.contains(key) {
        for requiredKey in dependentKeys where !object.keys.contains(requiredKey) {
          issues.append(
            .missingDependentProperty(key: requiredKey.rawValue, dependentOn: key.rawValue)
          )
        }
      }
      try throwMissingProperties(issues, at: location)
    }
  }
}

extension Keyword {
  /// Throws a single issue as it is, and several as one `keywordFailure` that the enclosing
  /// schema reports as separate errors.
  func throwMissingProperties(
    _ issues: [ValidationIssue],
    at location: JSONPointer
  ) throws(ValidationIssue) {
    guard let first = issues.first else { return }
    guard issues.count > 1 else { throw first }
    throw .keywordFailure(keyword: Self.name, errors: missingPropertyErrors(issues, at: location))
  }

  func missingPropertyErrors(
    _ issues: [ValidationIssue],
    at location: JSONPointer
  ) -> [ValidationError] {
    let absoluteLocation = context.absoluteKeywordLocation()
    // A schema may list a name twice.
    let messages = OrderedSet(issues.map(\.description))
    return messages.map {
      ValidationError(
        keyword: Self.name,
        message: $0,
        keywordLocation: context.location,
        absoluteKeywordLocation: absoluteLocation,
        instanceLocation: location
      )
    }
  }
}
