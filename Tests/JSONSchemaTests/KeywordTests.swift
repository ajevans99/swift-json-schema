import Foundation
import OrderedCollections
import Testing

@testable import JSONSchema

struct KeywordTests {
  struct AssertionKeywords {
    @Test func largeEnumPreservesJSONEqualityAndErrorOrder() throws {
      let values: [JSONValue] =
        (0 ..< 32).map { .string("option-\($0)") }
        + [
          try JSONValue.parse("1.0"),
          try JSONValue.parse(#"{"a":1,"b":[true,null]}"#),
          .string("\u{00E4}"),
          .string("option-0"),
        ]
      let keyword = Keywords.Enum(value: .array(values))
      for input in [
        JSONValue.string("option-0"), .string("option-31"),
        try JSONValue.parse("1e0"),
        try JSONValue.parse(#"{"b":[true,null],"a":1.00}"#),
        .string("\u{00E4}"),
      ] {
        #expect(throws: Never.self) {
          try keyword.validate(input)
        }
      }
      for input in [JSONValue.string("absent"), .string("a\u{0308}"), .boolean(true)] {
        #expect(throws: ValidationIssue.notEnumCase(value: input, allowedValues: values)) {
          try keyword.validate(input)
        }
      }
    }

    @Test func namesOfTypes() {
      let types: [(name: String, type: TypeSet)] = [
        ("string", .string), ("integer", .integer), ("number", .number), ("object", .object),
        ("array", .array), ("boolean", .boolean), ("null", .null),
      ]
      for (name, type) in types {
        #expect(TypeSet(named: name) == type)
        #expect(TypeSet(named: name + "s").isEmpty)
        #expect(TypeSet(named: String(name.dropLast())).isEmpty)
        #expect(TypeSet(named: name.uppercased()).isEmpty)
      }
      #expect(TypeSet(named: "").isEmpty)
      let keyword = Keywords.TypeKeyword(value: ["null", "any", 1, "string"])
      #expect(throws: ValidationIssue.typeMismatch(expected: [.null, .string], actual: .array)) {
        try keyword.validate([])
      }
    }

    /// Names that look the same are only reported once, even though they are different.
    @Test(arguments: [
      (["a", "b"], ["a", "b"]),
      (["a", "a"], ["a"]),
      (["\u{E4}", "a\u{308}"], ["\u{E4}"]),
    ])
    func missingNames(required: [String], reported: [String]) throws {
      for properties in [[:], Dictionary(required.map { ($0, true) }) { first, _ in first }] {
        let schema = try Schema(
          rawSchema: [
            "properties": .object(
              JSONValue.Object(stringKeyedPairs: properties.map { ($0.key, .boolean($0.value)) })
            ),
            "required": .array(required.map { .string($0) }),
          ],
          context: Context(dialect: .draft2020_12)
        )
        let errors = try #require(schema.validate([:]).errors)
        #expect(
          errors.map(\.message)
            == reported.map { "Required property '\($0)' is missing" }
        )
      }
    }

    @Test(arguments: [
      (JSONValue.string("hello"), true),
      (JSONValue.boolean(true), false),
      (JSONValue.number(1), false),
      (JSONValue.null, false),
    ])
    func singleType(instance: JSONValue, isValid: Bool) {
      let schemaValue: JSONValue = "string"
      let keyword = Keywords.TypeKeyword(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance)
        }
      } else {
        #expect(
          throws: ValidationIssue.typeMismatch(expected: [.string], actual: instance.primitive)
        ) {
          try keyword.validate(instance)
        }
      }
    }

    @Test(arguments: [
      (JSONValue.string("hello"), true),
      (JSONValue.boolean(true), true),
      (JSONValue.number(1), false),
      (JSONValue.null, false),
    ])
    func arrayType(instance: JSONValue, isValid: Bool) {
      let schemaValue: JSONValue = ["string", "boolean"]
      let keyword = Keywords.TypeKeyword(value: schemaValue)

      if isValid {
        #expect(throws: Never.self, "\(instance)") {
          try keyword.validate(instance)
        }
      } else {
        #expect(
          throws: ValidationIssue.typeMismatch(
            expected: [.string, .boolean],
            actual: instance.primitive
          )
        ) {
          try keyword.validate(instance)
        }
      }
    }

    @Test(arguments: [
      (JSONValue.string("hello"), true),
      (JSONValue.string("world"), false),
      (JSONValue.boolean(true), false),
      (JSONValue.number(1), true),
      (JSONValue.null, false),
    ])
    func enumKeyword(instance: JSONValue, isValid: Bool) {
      let schemaValue: JSONValue = ["hello", 1]
      let keyword = Keywords.Enum(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance)
        }
      } else {
        #expect(throws: ValidationIssue.notEnumCase(value: instance, allowedValues: ["hello", 1])) {
          try keyword.validate(instance)
        }
      }
    }

    @Test(arguments: [
      (JSONValue.string("hello"), true),
      (JSONValue.string("world"), false),
      (JSONValue.boolean(true), false),
      (JSONValue.number(1), false),
      (JSONValue.null, false),
    ])
    func const(instance: JSONValue, isValid: Bool) {
      let schemaValue: JSONValue = "hello"
      let keyword = Keywords.Constant(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance)
        }
      } else {
        #expect(throws: ValidationIssue.constantMismatch(expected: "hello", actual: instance)) {
          try keyword.validate(instance)
        }
      }
    }

    // MARK: - Numbers

    @Test(arguments: [
      (JSONValue.number(6), true),
      (JSONValue.number(4), true),
      (JSONValue.number(5), false),
      (JSONValue.string("2"), true),
      (JSONValue.null, true),
    ])
    func multipleOf(instance: JSONValue, isValid: Bool) throws {
      let schemaValue: JSONValue = 2
      let keyword = Keywords.MultipleOf(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance)
        }
      } else {
        let number = try #require(instance.numberLiteral)
        #expect(
          throws: ValidationIssue.notMultipleOf(number: number, multiple: JSONNumberLiteral(2))
        ) {
          try keyword.validate(instance)
        }
      }
    }

    @Test(arguments: [
      (JSONValue.number(5), true),
      (JSONValue.number(10), false),
      (JSONValue.string("5"), true),
      (JSONValue.null, true),
    ])
    func maximum(instance: JSONValue, isValid: Bool) throws {
      let schemaValue: JSONValue = 5
      let keyword = Keywords.Maximum(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance)
        }
      } else {
        let number = try #require(instance.numberLiteral)
        #expect(
          throws: ValidationIssue.exceedsMaximum(number: number, maximum: JSONNumberLiteral(5))
        ) {
          try keyword.validate(instance)
        }
      }
    }

    @Test(arguments: [
      (JSONValue.number(4.9), true),
      (JSONValue.number(5), false),
      (JSONValue.integer(4), true),
      (JSONValue.string("4"), true),
      (JSONValue.null, true),
    ])
    func exclusiveMaximum(instance: JSONValue, isValid: Bool) throws {
      let schemaValue: JSONValue = 5
      let keyword = Keywords.ExclusiveMaximum(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance)
        }
      } else {
        let number = try #require(instance.numberLiteral)
        #expect(
          throws: ValidationIssue.exceedsExclusiveMaximum(
            number: number,
            maximum: JSONNumberLiteral(5)
          )
        ) {
          try keyword.validate(instance)
        }
      }
    }

    @Test(arguments: [
      (JSONValue.number(5), true),
      (JSONValue.number(0), false),
      (JSONValue.integer(1), false),
      (JSONValue.string("5"), true),
      (JSONValue.null, true),
    ])
    func minimum(instance: JSONValue, isValid: Bool) throws {
      let schemaValue: JSONValue = 5
      let keyword = Keywords.Minimum(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance)
        }
      } else {
        let number = try #require(instance.numberLiteral)
        #expect(throws: ValidationIssue.belowMinimum(number: number, minimum: JSONNumberLiteral(5)))
        {
          try keyword.validate(instance)
        }
      }
    }

    @Test(arguments: [
      (JSONValue.number(5.1), true),
      (JSONValue.number(5), false),
      (JSONValue.integer(6), true),
      (JSONValue.string("6"), true),
      (JSONValue.null, true),
    ])
    func exclusiveMinimum(instance: JSONValue, isValid: Bool) throws {
      let schemaValue: JSONValue = 5
      let keyword = Keywords.ExclusiveMinimum(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance)
        }
      } else {
        let number = try #require(instance.numberLiteral)
        #expect(
          throws: ValidationIssue.belowExclusiveMinimum(
            number: number,
            minimum: JSONNumberLiteral(5)
          )
        ) {
          try keyword.validate(instance)
        }
      }
    }

    // MARK: - Strings

    @Test(arguments: [
      (JSONValue.string("hello"), true),
      (JSONValue.string("hello world"), false),
      // Length counts Unicode code points, not grapheme clusters (validation §6.3.1).
      // "e\u{301}" is one grapheme but two code points.
      (JSONValue.string(String(repeating: "e\u{301}", count: 3)), false),
      (JSONValue.string(String(repeating: "\u{1F600}", count: 5)), true),
      (JSONValue.number(123), true),
      (JSONValue.null, true),
    ])
    func maxLength(instance: JSONValue, isValid: Bool) {
      let schemaValue: JSONValue = 5
      let keyword = Keywords.MaxLength(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance)
        }
      } else {
        #expect(
          throws: ValidationIssue.exceedsMaxLength(
            string: instance.string ?? "",
            maxLength: 5
          )
        ) {
          try keyword.validate(instance)
        }
      }
    }

    @Test(arguments: [
      (JSONValue.string("hello"), true),
      (JSONValue.string("hi"), false),
      (JSONValue.string(String(repeating: "e\u{301}", count: 2)), true),
      (JSONValue.string("\u{1F600}\u{1F600}"), false),
      (JSONValue.number(123), true),
      (JSONValue.null, true),
    ])
    func minLength(instance: JSONValue, isValid: Bool) {
      let schemaValue: JSONValue = 3
      let keyword = Keywords.MinLength(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance)
        }
      } else {
        #expect(
          throws: ValidationIssue.belowMinLength(
            string: instance.string ?? "",
            minLength: 3
          )
        ) {
          try keyword.validate(instance)
        }
      }
    }

    @Test(arguments: [
      (JSONValue.string("hello123"), true),
      (JSONValue.string("hello"), false),
      (JSONValue.number(123), true),
      (JSONValue.null, true),
    ])
    func pattern(instance: JSONValue, isValid: Bool) {
      let schemaValue: JSONValue = "\\d"
      let keyword = Keywords.Pattern(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance)
        }
      } else {
        #expect(
          throws: ValidationIssue.patternMismatch(string: instance.string ?? "", pattern: "\\d")
        ) {
          try keyword.validate(instance)
        }
      }
    }

    @Test func patternUncompilableFailsClosed() {
      let keyword = Keywords.Pattern(value: "^(ab$")
      #expect(throws: ValidationIssue.invalidPattern(pattern: "^(ab$")) {
        try keyword.validate("anything")
      }
      #expect(throws: Never.self) {
        try keyword.validate(1)
      }
    }

    @Test func patternPropertiesUncompilableFailsClosed() {
      let keyword = Keywords.PatternProperties(value: ["^(ab$": true])
      var annotations: [any AnyAnnotation] = []
      #expect(throws: ValidationIssue.invalidPattern(pattern: "^(ab$")) {
        try keyword.validate(["property": 1], annotations: &annotations)
      }
      #expect(throws: Never.self) {
        try keyword.validate([:], annotations: &annotations)
      }
      #expect(throws: Never.self) {
        try keyword.validate(1, annotations: &annotations)
      }
    }

    @Test(arguments: [
      (JSONValue.string("test@example.com"), true),
      (JSONValue.string("invalid"), false),
      (JSONValue.number(1), true),
      (JSONValue.null, true),
    ])
    func format(instance: JSONValue, isValid: Bool) {
      let schemaValue: JSONValue = "email"
      let context = Context(
        dialect: .draft2020_12,
        formatValidators: [EmailFormatValidator()]
      )
      let keyword = Keywords.Format(value: schemaValue, context: context)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance)
        }
      } else {
        #expect(
          throws: ValidationIssue.invalidFormat(name: "email", value: instance.string ?? "")
        ) {
          try keyword.validate(instance)
        }
      }
    }

    // MARK: - Arrays

    @Test(arguments: [
      (JSONValue.array([1, 2, 3]), true),
      (JSONValue.array([1, 2, 3, 4, 5]), false),
      (JSONValue.string("not an array"), true),
    ])
    func maxItems(instance: JSONValue, isValid: Bool) {
      let schemaValue: JSONValue = 3
      let keyword = Keywords.MaxItems(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance)
        }
      } else {
        #expect(
          throws: ValidationIssue.exceedsMaxItems(
            count: instance.array?.count ?? 0,
            maxItems: 3
          )
        ) {
          try keyword.validate(instance)
        }
      }
    }

    @Test(arguments: [
      (JSONValue.array([1, 2, 3]), true),
      (JSONValue.array([1]), false),
      (JSONValue.string("not an array"), true),
    ])
    func minItems(instance: JSONValue, isValid: Bool) {
      let schemaValue: JSONValue = 2
      let keyword = Keywords.MinItems(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance)
        }
      } else {
        #expect(
          throws: ValidationIssue.belowMinItems(
            count: instance.array?.count ?? 0,
            minItems: 2
          )
        ) {
          try keyword.validate(instance)
        }
      }
    }

    @Test(arguments: [
      (JSONValue.array([1, 2, 3]), true),
      (JSONValue.array([1, 1, 2]), false),
      (JSONValue.string("not an array"), true),
    ])
    func uniqueItems(instance: JSONValue, isValid: Bool) {
      let schemaValue: JSONValue = true
      let keyword = Keywords.UniqueItems(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance)
        }
      } else {
        #expect(throws: ValidationIssue.itemsNotUnique) {
          try keyword.validate(instance)
        }
      }
    }

    @Test(arguments: [
      (JSONValue.array([1, 2, 3]), Keywords.Contains.ContainsAnnotationValue.everyIndex, true),
      (JSONValue.array([1, 2, 3, 4, 5]), .everyIndex, false),
      (JSONValue.string("not an array"), .everyIndex, true),
      (JSONValue.array([1, 2, 3]), .indicies([0, 2]), true),
      (JSONValue.array([1, 2, 3, 4, 5]), .indicies([0, 1, 2, 3]), false),
      (JSONValue.string("not an array"), .indicies([0, 2]), true),
    ])
    func maxContains(
      instance: JSONValue,
      containsAnnotation: Keywords.Contains.ContainsAnnotationValue,
      isValid: Bool
    ) {
      let schemaValue: JSONValue = 3
      let count =
        switch containsAnnotation {
        case .everyIndex: instance.array?.count ?? 0
        case .indicies(let indicies): indicies.count
        }
      let siblings = SiblingResults(matchCount: count)
      let keyword = Keywords.MaxContains(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance, beside: siblings)
        }
      } else {
        #expect(
          throws: ValidationIssue.containsExcessiveMatches(
            count: count,
            maxAllowed: 3
          )
        ) {
          try keyword.validate(instance, beside: siblings)
        }
      }
    }

    @Test(arguments: [
      (JSONValue.array([1, 2, 3]), Keywords.Contains.ContainsAnnotationValue.everyIndex, true),
      (JSONValue.array([1]), .everyIndex, false),
      (JSONValue.string("not an array"), .everyIndex, true),
      (JSONValue.array([1, 2, 3]), .indicies([0, 2]), true),
      (JSONValue.array([1, 2, 3, 4, 5]), .indicies([0, 1, 2, 3]), true),
      (JSONValue.array([1, 2, 3, 4, 5]), .indicies([3]), false),
      (JSONValue.string("not an array"), .indicies([0, 2]), true),
    ])
    func minContains(
      instance: JSONValue,
      containsAnnotation: Keywords.Contains.ContainsAnnotationValue,
      isValid: Bool
    ) {
      let schemaValue: JSONValue = 2
      let count =
        switch containsAnnotation {
        case .everyIndex: instance.array?.count ?? 0
        case .indicies(let indicies): indicies.count
        }
      let siblings = SiblingResults(matchCount: count)
      let keyword = Keywords.MinContains(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance, beside: siblings)
        }
      } else {
        #expect(
          throws: ValidationIssue.containsInsufficientMatches(
            count: count,
            required: 2
          )
        ) {
          try keyword.validate(instance, beside: siblings)
        }
      }
    }

    @Test(arguments: [
      (JSONValue.object(["a": 1, "b": 2]), true),
      (JSONValue.object(["a": 1, "b": 2, "c": 3]), false),
      (JSONValue.string("not an object"), true),
    ])
    func maxProperties(instance: JSONValue, isValid: Bool) {
      let schemaValue: JSONValue = 2
      let keyword = Keywords.MaxProperties(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance)
        }
      } else {
        #expect(
          throws: ValidationIssue.exceedsMaxProperties(
            count: instance.object?.count ?? 0,
            maxProperties: 2
          )
        ) {
          try keyword.validate(instance)
        }
      }
    }

    @Test(arguments: [
      (JSONValue.object(["a": 1, "b": 2]), true),
      (JSONValue.object(["a": 1]), false),
      (JSONValue.string("not an object"), true),
    ])
    func minProperties(instance: JSONValue, isValid: Bool) {
      let schemaValue: JSONValue = 2
      let keyword = Keywords.MinProperties(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance)
        }
      } else {
        #expect(
          throws: ValidationIssue.belowMinProperties(
            count: instance.object?.count ?? 0,
            minProperties: 2
          )
        ) {
          try keyword.validate(instance)
        }
      }
    }

    @Test(arguments: [
      (JSONValue.object(["a": 1, "b": 2]), true),
      (JSONValue.object(["a": 1]), false),
      (JSONValue.object(["a": 1, "b": 2, "c": 3]), true),
      (JSONValue.string("not an object"), true),
    ])
    func required(instance: JSONValue, isValid: Bool) {
      let schemaValue: JSONValue = ["a", "b"]
      let keyword = Keywords.Required(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance)
        }
      } else {
        #expect(throws: ValidationIssue.missingRequiredProperty(key: "b")) {
          try keyword.validate(instance)
        }
      }
    }

    @Test(arguments: [
      (JSONValue.object(["a": 1, "b": 2]), true),
      (JSONValue.object(["a": 1]), false),
      (JSONValue.object(["a": 1, "b": 2, "c": 3]), true),
      (JSONValue.string("not an object"), true),
    ])
    func dependentRequired(instance: JSONValue, isValid: Bool) {
      let schemaValue: JSONValue = ["a": ["b"]]
      let keyword = Keywords.DependentRequired(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance)
        }
      } else {
        #expect(throws: ValidationIssue.missingDependentProperty(key: "b", dependentOn: "a")) {
          try keyword.validate(instance)
        }
      }
    }
  }

  struct ApplicatorKeywords {

    // MARK: - Arrays

    @Test(arguments: [
      (
        JSONValue.array([1, "two", 3.0]), Keywords.PrefixItems.PrefixItemsAnnoationValue.everyIndex,
        true
      ),
      (JSONValue.array([1, "two", 3.0, true]), .largestIndex(2), true),
      (JSONValue.array([1, 2, 3]), nil, false),
      (JSONValue.string("not an array"), nil, true),
    ])
    func prefixItems(
      instance: JSONValue,
      expectedAnnotation: Keywords.PrefixItems.PrefixItemsAnnoationValue?,
      isValid: Bool
    ) {
      let schemaValue: JSONValue = [
        ["type": "integer"],
        ["type": "string"],
        ["type": "number"],
      ]

      var annotations: [any AnyAnnotation] = []
      let keyword = Keywords.PrefixItems(value: schemaValue)

      if isValid {
        #expect(throws: Never.self, "\(instance)") {
          try keyword.validate(instance, annotations: &annotations)
        }
      } else {
        #expect(throws: ValidationIssue.self) {
          try keyword.validate(instance, annotations: &annotations)
        }
      }
      #expect(
        annotations.value(of: Keywords.PrefixItems.self)
          == expectedAnnotation
      )
    }

    @Test(arguments: [
      (
        JSONValue.array(["one", "two", 3]),
        Keywords.PrefixItems.PrefixItemsAnnoationValue.largestIndex(1), true
      ),
      (JSONValue.array(["one", "two", "three"]), .largestIndex(1), false),
      (JSONValue.array(["one", "two", "three"]), .everyIndex, true),
      (JSONValue.array([1, "two", 3.0]), nil, false),
      (JSONValue.array([1, 2, 3]), nil, true),
      (JSONValue.string("not an array"), nil, true),
    ])
    func items(
      instance: JSONValue,
      prefixItemsAnnotaion: Keywords.PrefixItems.PrefixItemsAnnoationValue?,
      isValid: Bool
    ) {
      let schemaValue: JSONValue = ["type": "integer"]

      let prefixItemCount =
        switch prefixItemsAnnotaion {
        case .largestIndex(let index): index + 1
        case .everyIndex: instance.array?.count ?? 0
        case nil: 0
        }
      let siblings = SiblingResults(prefixItemCount: prefixItemCount)
      var annotations: [any AnyAnnotation] = []
      let keyword = Keywords.Items(value: schemaValue)

      if isValid {
        #expect(throws: Never.self, "\(instance)") {
          try keyword.validate(instance, beside: siblings, annotations: &annotations)
        }
      } else {
        #expect(throws: ValidationIssue.self, "\(instance)") {
          try keyword.validate(instance, beside: siblings, annotations: &annotations)
        }
      }
      // Nil when invalid, true when valid
      #expect(annotations.value(of: Keywords.Items.self) != !isValid)
    }

    @Test(arguments: [
      (JSONValue.array([1, 2, 3]), Keywords.Contains.ContainsAnnotationValue.everyIndex, true),
      (JSONValue.array([1, "two", 3]), .indicies([0, 2]), true),
      (JSONValue.array(["one", "two", "three"]), nil, false),
      (JSONValue.string("not an array"), nil, true),
    ])
    func contains(
      instance: JSONValue,
      expectedAnnotation: Keywords.Contains.ContainsAnnotationValue?,
      isValid: Bool
    ) {
      let schemaValue: JSONValue = ["type": "integer"]

      var annotations: [any AnyAnnotation] = []
      let keyword = Keywords.Contains(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance, annotations: &annotations)
        }
      } else {
        #expect(
          throws: ValidationIssue.containsInsufficientMatches(
            count: instance.array?.count ?? 0,
            required: 1
          )
        ) {
          try keyword.validate(instance, annotations: &annotations)
        }
      }
      #expect(
        annotations.value(of: Keywords.Contains.self)
          == expectedAnnotation
      )
    }

    // MARK: - Objects

    @Test(arguments: [
      (JSONValue.object(["a": 1, "b": 2]), OrderedSet(["a", "b"]), true),
      // After fixing the Properties annotation suppression bug (issue:
      // unevaluatedProperties cascade), the annotation MUST record every
      // property name this keyword applied to even when one or more
      // sub-validations failed. Both `a` and `b` were matched by
      // `properties`; the failure of `b`'s subschema does not retract that.
      (JSONValue.object(["a": 1, "b": "string"]), OrderedSet(["a", "b"]), false),
      (JSONValue.object(["a": 1]), OrderedSet(["a"]), true),
      (JSONValue.object(["b": 2]), OrderedSet(["b"]), true),
      (JSONValue.object(["c": 3]), OrderedSet([]), true),
      (JSONValue.string("not an object"), nil, true),
    ])
    func properties(instance: JSONValue, expectedAnnotation: OrderedSet<JSONKey>?, isValid: Bool) {
      let schemaValue: JSONValue = [
        "a": ["type": "integer"],
        "b": ["type": "integer"],
      ]

      var annotations: [any AnyAnnotation] = []
      let keyword = Keywords.Properties(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance, annotations: &annotations)
        }
      } else {
        #expect(throws: ValidationIssue.self) {
          try keyword.validate(instance, annotations: &annotations)
        }
      }
      #expect(
        annotations.value(of: Keywords.Properties.self)
          == expectedAnnotation
      )
    }

    @Test(arguments: [
      (JSONValue.object(["a1": 1, "b2": 2]), OrderedSet(["a1", "b2"]), true),
      // Annotation must record every property name matched by a pattern,
      // even if one or more sub-validations failed (see `properties` above).
      (JSONValue.object(["a1": 1, "b2": "string"]), OrderedSet(["a1", "b2"]), false),
      (JSONValue.object(["a1": 1]), OrderedSet(["a1"]), true),
      (JSONValue.object(["b2": 2]), OrderedSet(["b2"]), true),
      (JSONValue.object(["c3": 3]), OrderedSet([]), true),
      (JSONValue.string("not an object"), nil, true),
    ])
    func patternProperties(
      instance: JSONValue,
      expectedAnnotation: OrderedSet<JSONKey>?,
      isValid: Bool
    ) {
      let schemaValue: JSONValue = [
        "a\\d": ["type": "integer"],
        "b\\d": ["type": "integer"],
      ]

      var annotations: [any AnyAnnotation] = []
      let keyword = Keywords.PatternProperties(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance, annotations: &annotations)
        }
      } else {
        #expect(throws: ValidationIssue.self) {
          try keyword.validate(instance, annotations: &annotations)
        }
      }
      #expect(
        annotations.value(of: Keywords.PatternProperties.self)
          == expectedAnnotation
      )
    }

    @Test(arguments: [
      (JSONValue.object(["a": 1, "b": 2, "c": 3]), OrderedSet(["c"]), true),
      // Annotation must record every key this keyword applied to (i.e.
      // every key not already covered by `properties`/`patternProperties`),
      // even if the sub-validation failed (see `properties` above).
      (JSONValue.object(["a": 1, "b": 2, "c": "string"]), OrderedSet(["c"]), false),
      (JSONValue.object(["a": 1, "b": 2]), OrderedSet([]), true),
      (JSONValue.object(["c": 3]), OrderedSet(["c"]), true),
      (JSONValue.string("not an object"), nil, true),
    ])
    func additionalProperties(
      instance: JSONValue,
      expectedAnnotation: OrderedSet<JSONKey>?,
      isValid: Bool
    ) {
      let schemaValue: JSONValue = ["type": "integer"]

      var siblings = SiblingResults()
      for name: JSONKey in ["a", "b"] {
        guard let position = instance.object?.keys.firstIndex(of: name) else { continue }
        var storage = PositionStorage()
        siblings.namedMembers.insert(position, of: 3, in: &storage)
      }
      var annotations: [any AnyAnnotation] = []
      let keyword = Keywords.AdditionalProperties(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance, beside: siblings, annotations: &annotations)
        }
      } else {
        #expect(throws: ValidationIssue.self) {
          try keyword.validate(instance, beside: siblings, annotations: &annotations)
        }
      }
      #expect(
        annotations.value(of: Keywords.AdditionalProperties.self)
          == expectedAnnotation
      )
    }

    @Test(arguments: [
      (JSONValue.object(["a": 1, "b": 2]), true),
      (JSONValue.object(["a": 1, "b": "invalid"]), true),
      (JSONValue.object(["a": 1, "b": 2, "c": 3]), true),
      (JSONValue.object(["a": 1, "0": 2]), false),
      (JSONValue.string("not an object"), true),
    ])
    func propertyNames(instance: JSONValue, isValid: Bool) {
      let schemaValue: JSONValue = ["pattern": "^[a-z]+$"]

      var annotations: [any AnyAnnotation] = []
      let keyword = Keywords.PropertyNames(value: schemaValue)

      if isValid {
        #expect(throws: Never.self) {
          try keyword.validate(instance, annotations: &annotations)
        }
      } else {
        #expect(throws: ValidationIssue.self, "\(instance)") {
          try keyword.validate(instance, annotations: &annotations)
        }
      }
    }
  }
}

extension Keyword {
  init(
    value: JSONValue,
    location: JSONPointer = .init(),
    context: Context = .init(dialect: .draft2020_12)
  ) {
    self.init(
      value: value,
      context: KeywordContext(
        context: context,
        position: .root(location),
        resource: SchemaResource(uri: URL(fileURLWithPath: #file))
      )
    )
  }
}
