import OrderedCollections

/// A keyword that applies subschemas to the instance or to its members or elements.
protocol ApplicatorKeyword: AnnotationProducingKeyword, FailureSource {}

extension ApplicatorKeyword {
  package static var vocabulary: String {
    "https://json-schema.org/draft/2020-12/vocab/applicator"
  }

  package var role: KeywordRole { .other([]) }
}

protocol UnevaluatedKeyword: ApplicatorKeyword {}

extension UnevaluatedKeyword {
  package static var vocabulary: String {
    "https://json-schema.org/draft/2020-12/vocab/unevaluated"
  }
}

// MARK: - Arrays

extension Keywords {
  /// https://json-schema.org/draft/2020-12/json-schema-core#name-prefixitems
  package final class PrefixItems: ApplicatorKeyword, AnnotatingKeyword, SubschemaContainer {
    package static let name = "prefixItems"

    package let value: JSONValue
    package let context: KeywordContext

    private let subschemas: [CompiledSchema]

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.subschemas = context.compileElements(value, of: Self.name)
    }

    func subschema(at member: JSONPointer.Component?) -> Unmanaged<CompiledSchema>? {
      subschemas.element(at: member, of: value)
    }

    package typealias AnnotationValue = PrefixItemsAnnoationValue

    package enum PrefixItemsAnnoationValue: AnnotationValueConvertible {
      /// The largest index to which this keyword applied a subschema
      case largestIndex(Int)
      /// Applied when subschema applies to every index of the instance
      case everyIndex

      package var value: JSONValue {
        switch self {
        case .largestIndex(let int):
          return .integer(int)
        case .everyIndex:
          return true
        }
      }

      package func merged(with other: PrefixItemsAnnoationValue) -> PrefixItemsAnnoationValue {
        switch (self, other) {
        case (.everyIndex, _):
          .everyIndex
        case (_, .everyIndex):
          .everyIndex
        case (.largestIndex(let lhs), .largestIndex(let rhs)):
          .largestIndex(lhs > rhs ? lhs : rhs)
        }
      }
    }

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      guard case .array(let elements) = instance, !elements.isEmpty, !subschemas.isEmpty else {
        return .valid
      }

      let failures = evaluation.failureCount
      let count = min(elements.count, subschemas.count)
      for index in 0 ..< count {
        let outcome = subschemas.withBorrowedElement(at: index) {
          evaluation.apply($0, to: elements[index], at: index)
        }
        if outcome != .valid,
          let result = evaluation.settle(self, after: outcome, since: failures)
        {
          return result
        }
      }
      guard evaluation.failureCount == failures else {
        return evaluation.conclude(self, since: failures)
      }

      siblings.prefixItemCount = count
      evaluation.markEvaluated(allBelow: count)
      evaluation.annotate(
        self,
        count == elements.count ? .all : .first(Int32(truncatingIfNeeded: count))
      )
      return .valid
    }

    func makeAnnotation(
      _ value: EvaluationLog.Annotation.Value,
      at location: AnnotatedLocation
    ) -> any AnyAnnotation {
      let extent: PrefixItemsAnnoationValue =
        if case .first(let count) = value { .largestIndex(Int(count) - 1) } else { .everyIndex }
      return Annotation<PrefixItems>(
        keyword: self,
        instanceLocation: location.pointer,
        value: extent
      )
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-core#name-items
  package final class Items: ApplicatorKeyword, AnnotatingKeyword, SubschemaContainer {
    package static let name = "items"

    package let value: JSONValue
    package let context: KeywordContext

    let subschema: CompiledSchema

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.subschema = context.compileValue(value, of: Self.name)
    }

    func subschema(at member: JSONPointer.Component?) -> Unmanaged<CompiledSchema>? {
      member == nil ? subschema.unlessInvalid(value) : nil
    }

    package typealias AnnotationValue = Bool

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      guard case .array(let elements) = instance, siblings.prefixItemCount < elements.count else {
        return .valid
      }

      let failures = evaluation.failureCount
      for index in siblings.prefixItemCount ..< elements.count {
        let outcome = evaluation.apply(subschema, to: elements[index], at: index)
        if outcome != .valid,
          let result = evaluation.settle(self, after: outcome, since: failures)
        {
          return result
        }
      }
      guard evaluation.failureCount == failures else {
        return evaluation.conclude(self, since: failures)
      }

      evaluation.markEvaluated(allBelow: elements.count)
      evaluation.annotate(self, .all)
      return .valid
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-core#name-contains
  package final class Contains: ApplicatorKeyword, AnnotatingKeyword, SubschemaContainer {
    package static let name = "contains"

    package let value: JSONValue
    package let context: KeywordContext

    private let subschema: CompiledSchema

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.subschema = context.compileValue(value, of: Self.name)
    }

    func subschema(at member: JSONPointer.Component?) -> Unmanaged<CompiledSchema>? {
      member == nil ? subschema.unlessInvalid(value) : nil
    }

    package typealias AnnotationValue = ContainsAnnotationValue

    package enum ContainsAnnotationValue: AnnotationValueConvertible {
      /// Array of indicies to which the keyword validates
      case indicies([Int])
      /// Applied when subschema validates successfully when applied to every index of the instance
      case everyIndex

      package var value: JSONValue {
        switch self {
        case .indicies(let array):
          .array(array.map { .integer($0) })
        case .everyIndex:
          true
        }
      }

      package func merged(with other: ContainsAnnotationValue) -> ContainsAnnotationValue {
        switch (self, other) {
        case (.indicies(let lhs), .indicies(let rhs)):
          .indicies(lhs + rhs)
        case (.everyIndex, _), (_, .everyIndex):
          .everyIndex
        }
      }
    }

    func issue(with instance: JSONValue, detail: Int) -> ValidationIssue {
      .containsInsufficientMatches(count: instance.array?.count ?? 0, required: 1)
    }

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      guard case .array(let elements) = instance else { return .valid }

      let failures = evaluation.failureCount
      var matches = PositionSet()
      var matchCount = 0
      for index in 0 ..< elements.count {
        let outcome = evaluation.attempt { $0.apply(subschema, to: elements[index], at: index) }
        switch outcome {
        case .valid:
          if !siblings.countsMatches, evaluation.canStop(afterSuccessDespite: context.risks) {
            return .valid
          }
          matches.insert(index, of: elements.count, in: &evaluation.positionStorage)
          matchCount += 1
        case .invalid:
          evaluation.discardFailures(since: failures)
        case .incomplete:
          return evaluation.abandon(self, since: failures)
        }
      }

      if matchCount == 0 && !siblings.allowsNoMatches {
        return evaluation.fail(self)
      }

      siblings.matchCount = matchCount
      evaluation.markEvaluated(matches)
      evaluation.annotate(self, positions: matches, count: matchCount, of: elements.count)
      return .valid
    }

    func makeAnnotation(
      _ value: EvaluationLog.Annotation.Value,
      at location: AnnotatedLocation
    ) -> any AnyAnnotation {
      let matches: ContainsAnnotationValue =
        if case .all = value { .everyIndex } else { .indicies(location.positions(for: value)) }
      return Annotation<Contains>(
        keyword: self,
        instanceLocation: location.pointer,
        value: matches
      )
    }
  }
}

// MARK: - Objects

extension Keywords {
  /// https://json-schema.org/draft/2020-12/json-schema-core#name-properties
  package final class Properties: ApplicatorKeyword, AnnotatingKeyword, SubschemaContainer {
    package static let name = "properties"

    package let value: JSONValue
    package let context: KeywordContext

    private let names: NameTable
    private let subschemas: [CompiledSchema]

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      let members = context.compileMembers(value, of: Self.name)
      self.names = NameTable(members.names)
      self.subschemas = members.schemas
      context.propertyNames = names
    }

    func subschema(at member: JSONPointer.Component?) -> Unmanaged<CompiledSchema>? {
      guard let member, let position = names.position(of: member.key) else { return nil }
      return subschemas.withBorrowedElement(at: position) { .passUnretained($0) }
    }

    package typealias AnnotationValue = OrderedSet<JSONKey>

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      guard case .object(let members) = instance else { return .valid }

      let failures = evaluation.failureCount
      var matches = PositionSet()
      var matchCount = 0
      var next = 0
      for position in 0 ..< members.count {
        // Members are often in the same order as their schemas.
        guard let index = names.position(of: members.keys[position], expected: next) else {
          continue
        }
        next = index + 1
        if index < 64 { siblings.foundProperties |= 1 &<< UInt64(index) }
        let outcome = subschemas.withBorrowedElement(at: index) {
          evaluation.apply(
            $0,
            to: members.values[position],
            at: position,
            keepingAnnotations: .always
          )
        }
        if outcome != .valid,
          let result = evaluation.settle(self, after: outcome, since: failures)
        {
          return result
        }
        matches.insert(position, of: members.count, in: &evaluation.positionStorage)
        matchCount += 1
      }

      // The `properties` annotation MUST record every property name this
      // keyword applied to, regardless of whether the sub-validation passed.
      // Annotate before concluding so that a failing sub-property does
      // not suppress the annotation — otherwise sibling
      // `unevaluatedProperties: false` reads every applicable property as
      // "unevaluated" and cascades a spurious error to every ancestor.
      // See JSON Schema 2020-12 core §10.3.2.1: the annotation is "the set
      // of instance property names matched by this keyword."
      siblings.namedMembers.formUnion(matches, in: &evaluation.positionStorage)
      evaluation.markEvaluated(matches)
      evaluation.annotate(self, positions: matches, count: matchCount, of: members.count)
      return evaluation.conclude(self, since: failures)
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-core#name-patternproperties
  package final class PatternProperties: ApplicatorKeyword, AnnotatingKeyword {
    package static let name = "patternProperties"

    package let value: JSONValue
    package let context: KeywordContext

    private let patterns: [SchemaPattern]
    private let subschemas: [CompiledSchema]
    private let uncompilablePattern: String?

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context

      var patterns: [SchemaPattern] = []
      var subschemas: [CompiledSchema] = []
      var uncompilablePattern: String?
      for (name, rawSchema) in value.object ?? [:] {
        guard let pattern = try? SchemaPattern(name.rawValue) else {
          uncompilablePattern = uncompilablePattern ?? name.rawValue
          continue
        }
        if let schema = try? context.compile(rawSchema, in: Self.name, at: .key(name)) {
          patterns.append(pattern)
          subschemas.append(schema)
        }
      }
      self.patterns = patterns
      self.subschemas = subschemas
      self.uncompilablePattern = uncompilablePattern
    }

    package typealias AnnotationValue = OrderedSet<JSONKey>

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      guard case .object(let members) = instance else { return .valid }
      // Fail closed: with an uncompilable pattern we can't tell which properties it applies to.
      if let uncompilablePattern, !members.isEmpty {
        return evaluation.fail(self, .invalidPattern(pattern: uncompilablePattern))
      }

      let failures = evaluation.failureCount
      var matches = PositionSet()
      var matchCount = 0
      for position in 0 ..< members.count {
        let name = members.keys[position].rawValue
        var isMatched = false
        for index in patterns.indices
        where patterns.withBorrowedElement(at: index, { $0.matches(name) }) {
          let outcome = subschemas.withBorrowedElement(at: index) {
            evaluation.apply($0, to: members.values[position], at: position)
          }
          if outcome != .valid,
            let result = evaluation.settle(self, after: outcome, since: failures)
          {
            return result
          }
          isMatched = true
        }
        if isMatched {
          matches.insert(position, of: members.count, in: &evaluation.positionStorage)
          matchCount += 1
        }
      }

      // See `Properties` for the rationale: `unevaluatedProperties` must see
      // the property names this keyword applied to, even when one or more
      // sub-validations failed.
      siblings.namedMembers.formUnion(matches, in: &evaluation.positionStorage)
      evaluation.markEvaluated(matches)
      evaluation.annotate(self, positions: matches, count: matchCount, of: members.count)
      return evaluation.conclude(self, since: failures)
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-core#name-additionalproperties
  package final class AdditionalProperties: ApplicatorKeyword, AnnotatingKeyword, SubschemaContainer
  {
    package static let name = "additionalProperties"

    package let value: JSONValue
    package let context: KeywordContext

    let subschema: CompiledSchema

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.subschema = context.compileValue(value, of: Self.name)
    }

    func subschema(at member: JSONPointer.Component?) -> Unmanaged<CompiledSchema>? {
      member == nil ? subschema.unlessInvalid(value) : nil
    }

    package typealias AnnotationValue = OrderedSet<JSONKey>

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      guard case .object(let members) = instance else { return .valid }

      let failures = evaluation.failureCount
      var matches = PositionSet()
      var matchCount = 0
      for position in 0 ..< members.count
      where !siblings.namedMembers.contains(position, in: evaluation.positionStorage) {
        let outcome = evaluation.apply(subschema, to: members.values[position], at: position)
        if outcome != .valid,
          let result = evaluation.settle(self, after: outcome, since: failures)
        {
          return result
        }
        matches.insert(position, of: members.count, in: &evaluation.positionStorage)
        matchCount += 1
      }

      // See `Properties` for the rationale: `unevaluatedProperties` must see
      // every property name this keyword applied to, even when one or more
      // sub-validations failed.
      evaluation.markEvaluated(matches)
      evaluation.annotate(self, positions: matches, count: matchCount, of: members.count)
      return evaluation.conclude(self, since: failures)
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-core#name-propertynames
  package final class PropertyNames: ApplicatorKeyword, SubschemaContainer {
    package static let name = "propertyNames"

    package let value: JSONValue
    package let context: KeywordContext

    private let subschema: CompiledSchema

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.subschema = context.compileValue(value, of: Self.name)
    }

    func subschema(at member: JSONPointer.Component?) -> Unmanaged<CompiledSchema>? {
      member == nil ? subschema.unlessInvalid(value) : nil
    }

    package typealias AnnotationValue = Never

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      guard case .object(let members) = instance else { return .valid }

      let failures = evaluation.failureCount
      for position in 0 ..< members.count {
        let outcome = evaluation.apply(subschema, toName: members.keys[position], at: position)
        if outcome != .valid,
          let result = evaluation.settle(self, after: outcome, since: failures)
        {
          return result
        }
      }
      return evaluation.conclude(self, since: failures)
    }
  }
}

// MARK: - In Place (Logic)

extension Keywords {
  /// https://json-schema.org/draft/2020-12/json-schema-core#name-allof
  package final class AllOf: ApplicatorKeyword, SubschemaContainer {
    package static let name = "allOf"
    package static let appliesInPlace = true

    package let value: JSONValue
    package let context: KeywordContext

    private let subschemas: [CompiledSchema]

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.subschemas = context.compileElements(value, of: Self.name)
    }

    func subschema(at member: JSONPointer.Component?) -> Unmanaged<CompiledSchema>? {
      subschemas.element(at: member, of: value)
    }

    package typealias AnnotationValue = Never

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      let failures = evaluation.failureCount
      for index in subschemas.indices {
        // Per spec §10.2.1.1, allOf produces no annotations of its own, but the
        // annotations of each successful subschema propagate to the surrounding
        // schema. A failing subschema's annotations MUST NOT leak through, or
        // sibling `unevaluatedProperties`/`unevaluatedItems` will treat
        // properties/indices "matched" by a failed branch as evaluated.
        let outcome = subschemas.withBorrowedElement(at: index) {
          evaluation.apply($0, to: instance)
        }
        if outcome != .valid,
          let result = evaluation.settle(self, after: outcome, since: failures)
        {
          return result
        }
      }
      return evaluation.conclude(self, since: failures)
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-core#name-anyof
  package final class AnyOf: ApplicatorKeyword, SubschemaContainer {
    package static let name = "anyOf"
    package static let appliesInPlace = true

    package let value: JSONValue
    package let context: KeywordContext

    private let subschemas: [CompiledSchema]

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.subschemas = context.compileElements(value, of: Self.name)
    }

    func subschema(at member: JSONPointer.Component?) -> Unmanaged<CompiledSchema>? {
      subschemas.element(at: member, of: value)
    }

    package typealias AnnotationValue = Never

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      let failures = evaluation.failureCount
      var isValid = false
      for index in subschemas.indices {
        // Per spec §10.2.1.2, anyOf collects annotations only from MATCHING
        // (passing) subschemas, so every one has to be applied. Merging from
        // failing branches would cause sibling
        // `unevaluatedProperties`/`unevaluatedItems` to treat properties/indices
        // "matched" by a non-applicable branch as evaluated.
        let outcome = subschemas.withBorrowedElement(at: index) { subschema in
          evaluation.attempt { $0.apply(subschema, to: instance) }
        }
        switch outcome {
        case .valid:
          isValid = true
          if evaluation.canStop(afterSuccessDespite: context.risks) {
            evaluation.discardFailures(since: failures)
            return .valid
          }
        case .invalid: break
        case .incomplete: return evaluation.abandon(self, since: failures)
        }
      }

      if isValid {
        evaluation.discardFailures(since: failures)
        return .valid
      }
      return evaluation.conclude(self, since: failures)
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-core#name-oneof
  package final class OneOf: ApplicatorKeyword, SubschemaContainer {
    package static let name = "oneOf"
    package static let appliesInPlace = true

    package let value: JSONValue
    package let context: KeywordContext

    private let subschemas: [CompiledSchema]

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.subschemas = context.compileElements(value, of: Self.name)
    }

    func subschema(at member: JSONPointer.Component?) -> Unmanaged<CompiledSchema>? {
      subschemas.element(at: member, of: value)
    }

    package typealias AnnotationValue = Never

    func issue(with instance: JSONValue, detail: Int) -> ValidationIssue {
      .oneOfFailed(errors: [])
    }

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      let failures = evaluation.failureCount
      var validCount = 0
      for index in subschemas.indices {
        let outcome = subschemas.withBorrowedElement(at: index) { subschema in
          evaluation.attempt { $0.apply(subschema, to: instance) }
        }
        switch outcome {
        case .valid:
          validCount += 1
          if validCount > 1, evaluation.canStop(afterFailureDespite: context.risks) {
            return evaluation.fail(self, causedByFailuresSince: failures)
          }
        case .invalid: break
        case .incomplete: return evaluation.abandon(self, since: failures)
        }
      }

      if validCount == 1 {
        evaluation.discardFailures(since: failures)
        return .valid
      }
      // Surface the per-subschema failures so consumers walking the
      // `errors:` tree (UIs, error renderers, debuggers) can see *why*
      // each branch failed instead of getting an opaque "did not match
      // exactly one schema" with no children.
      //
      // Note this naturally produces an empty `errors:` array when all
      // subschemas match, because matching subschemas contribute no errors.
      // The failure is then the keyword-level "exactly one" rule, not any
      // individual subschema's verdict.
      return evaluation.fail(self, causedByFailuresSince: failures)
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-core#section-10.2.1.4
  package final class Not: ApplicatorKeyword, SubschemaContainer {
    package static let name = "not"
    package static let appliesInPlace = true

    package let value: JSONValue
    package let context: KeywordContext

    private let subschema: CompiledSchema

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.subschema = context.compileValue(value, of: Self.name)
    }

    func subschema(at member: JSONPointer.Component?) -> Unmanaged<CompiledSchema>? {
      member == nil ? subschema.unlessInvalid(value) : nil
    }

    package typealias AnnotationValue = Never

    func issue(with instance: JSONValue, detail: Int) -> ValidationIssue {
      .notFailed
    }

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      let failures = evaluation.failureCount
      switch evaluation.attempt({ $0.apply(subschema, to: instance) }) {
      case .valid:
        return evaluation.fail(self)
      case .invalid:
        evaluation.discardFailures(since: failures)
        return .valid
      case .incomplete:
        return evaluation.abandon(self, since: failures)
      }
    }
  }
}

// MARK: - In Place (Conditionally)

extension Keywords {
  /// https://json-schema.org/draft/2020-12/json-schema-core#name-if
  package final class If: ApplicatorKeyword, SubschemaContainer {
    package static let name = "if"
    package static let appliesInPlace = true

    package let value: JSONValue
    package let context: KeywordContext

    private let subschema: CompiledSchema

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.subschema = context.compileValue(value, of: Self.name)
    }

    func subschema(at member: JSONPointer.Component?) -> Unmanaged<CompiledSchema>? {
      member == nil ? subschema.unlessInvalid(value) : nil
    }

    package typealias AnnotationValue = Never

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      let failures = evaluation.failureCount
      // Per JSON Schema 2020-12 core §10.2.2.1, `if` only contributes to
      // annotation collection when its subschema validates successfully —
      // otherwise sibling `unevaluatedProperties`/`unevaluatedItems` would
      // treat properties/indices "matched" by a failed `if` branch as
      // evaluated. Mirrors the filter already in `allOf`/`anyOf`/`oneOf`.
      switch evaluation.attempt({ $0.apply(subschema, to: instance) }) {
      case .valid:
        siblings.condition = true
      case .invalid:
        evaluation.discardFailures(since: failures)
        siblings.condition = false
      case .incomplete:
        return evaluation.abandon(self, since: failures)
      }
      return .valid
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-core#name-then
  package final class Then: ApplicatorKeyword, SubschemaContainer {
    package static let name = "then"
    package static let appliesInPlace = true

    package let value: JSONValue
    package let context: KeywordContext

    private let subschema: CompiledSchema

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.subschema = context.compileValue(value, of: Self.name)
    }

    func subschema(at member: JSONPointer.Component?) -> Unmanaged<CompiledSchema>? {
      member == nil ? subschema.unlessInvalid(value) : nil
    }

    package typealias AnnotationValue = Never

    func issue(with instance: JSONValue, detail: Int) -> ValidationIssue {
      .conditionalFailed(condition: "then", errors: [])
    }

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      guard siblings.condition == true else { return .valid }

      let failures = evaluation.failureCount
      switch evaluation.apply(subschema, to: instance) {
      case .valid:
        return .valid
      case .invalid:
        return evaluation.fail(self, causedByFailuresSince: failures)
      case .incomplete:
        return evaluation.abandon(self, since: failures)
      }
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-core#name-else
  package final class Else: ApplicatorKeyword, SubschemaContainer {
    package static let name = "else"
    package static let appliesInPlace = true

    package let value: JSONValue
    package let context: KeywordContext

    private let subschema: CompiledSchema

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.subschema = context.compileValue(value, of: Self.name)
    }

    func subschema(at member: JSONPointer.Component?) -> Unmanaged<CompiledSchema>? {
      member == nil ? subschema.unlessInvalid(value) : nil
    }

    package typealias AnnotationValue = Never

    func issue(with instance: JSONValue, detail: Int) -> ValidationIssue {
      .conditionalFailed(condition: "else", errors: [])
    }

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      guard siblings.condition == false else { return .valid }

      let failures = evaluation.failureCount
      switch evaluation.apply(subschema, to: instance) {
      case .valid:
        return .valid
      case .invalid:
        return evaluation.fail(self, causedByFailuresSince: failures)
      case .incomplete:
        return evaluation.abandon(self, since: failures)
      }
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-core#name-dependentschemas
  package final class DependentSchemas: ApplicatorKeyword, SubschemaContainer {
    package static let name = "dependentSchemas"
    package static let appliesInPlace = true

    package let value: JSONValue
    package let context: KeywordContext

    /// In the order that they were declared in, which is the order that errors are reported in.
    private let names: ContiguousArray<JSONKey>
    private let subschemas: [CompiledSchema]

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      (names, subschemas) = context.compileMembers(value, of: Self.name)
    }

    func subschema(at member: JSONPointer.Component?) -> Unmanaged<CompiledSchema>? {
      guard let member, let index = names.firstIndex(of: member.key) else { return nil }
      return subschemas.withBorrowedElement(at: index) { .passUnretained($0) }
    }

    package typealias AnnotationValue = Never

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      guard case .object(let members) = instance else { return .valid }

      let failures = evaluation.failureCount
      for index in names.indices where members.keys.contains(names[index]) {
        // Per spec §10.2.2.4, dependentSchemas collects annotations only from
        // matching (passing) subschemas — the same rule as in-place applicators
        // like allOf/anyOf.
        let outcome = subschemas.withBorrowedElement(at: index) {
          evaluation.apply($0, to: instance)
        }
        if outcome != .valid,
          let result = evaluation.settle(self, after: outcome, since: failures)
        {
          return result
        }
      }
      return evaluation.conclude(self, since: failures)
    }
  }
}

// MARK: - Unevaluated Locations

extension Keywords {
  /// https://json-schema.org/draft/2020-12/json-schema-core#name-unevaluateditems
  package final class UnevaluatedItems: UnevaluatedKeyword, AnnotatingKeyword, SubschemaContainer {
    package static let name = "unevaluatedItems"

    package let value: JSONValue
    package let context: KeywordContext

    private let subschema: CompiledSchema

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.subschema = context.compileValue(value, of: Self.name)
    }

    func subschema(at member: JSONPointer.Component?) -> Unmanaged<CompiledSchema>? {
      member == nil ? subschema.unlessInvalid(value) : nil
    }

    package typealias AnnotationValue = Bool

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      guard case .array(let elements) = instance,
        // Nested unevaluatedItems take precedence.
        // See "unevaluatedItems with nested unevaluatedItems" from JSON schema test suite.
        let evaluated = evaluation.evaluatedPositions
      else { return .valid }

      let failures = evaluation.failureCount
      var hasUnevaluatedItems = false
      for index in 0 ..< elements.count
      where !evaluated.contains(index, in: evaluation.positionStorage) {
        hasUnevaluatedItems = true
        let outcome = evaluation.apply(
          subschema,
          to: elements[index],
          at: index,
          keepingAnnotations: .always
        )
        if outcome != .valid,
          let result = evaluation.settle(self, after: outcome, since: failures)
        {
          return result
        }
      }
      if hasUnevaluatedItems, evaluation.failureCount == failures {
        evaluation.markAllEvaluated()
        evaluation.annotate(self, .all)
      }
      return evaluation.conclude(self, since: failures)
    }
  }

  /// https://json-schema.org/draft/2020-12/json-schema-core#name-unevaluatedproperties
  package final class UnevaluatedProperties: UnevaluatedKeyword, AnnotatingKeyword,
    SubschemaContainer
  {
    package static let name = "unevaluatedProperties"

    package let value: JSONValue
    package let context: KeywordContext

    private let subschema: CompiledSchema

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.subschema = context.compileValue(value, of: Self.name)
    }

    func subschema(at member: JSONPointer.Component?) -> Unmanaged<CompiledSchema>? {
      member == nil ? subschema.unlessInvalid(value) : nil
    }

    package typealias AnnotationValue = OrderedSet<JSONKey>

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      guard case .object(let members) = instance,
        // Nested unevaluatedProperties take precedence.
        // See "unevaluatedProperties with nested unevaluatedProperties" from JSON schema test
        // suite.
        let evaluated = evaluation.evaluatedPositions
      else { return .valid }

      let failures = evaluation.failureCount
      var matches = PositionSet()
      var matchCount = 0
      for position in 0 ..< members.count
      where !evaluated.contains(position, in: evaluation.positionStorage) {
        let outcome = evaluation.apply(
          subschema,
          to: members.values[position],
          at: position,
          keepingAnnotations: .always
        )
        if outcome != .valid,
          let result = evaluation.settle(self, after: outcome, since: failures)
        {
          return result
        }
        matches.insert(position, of: members.count, in: &evaluation.positionStorage)
        matchCount += 1
      }
      if evaluation.failureCount == failures {
        evaluation.markAllEvaluated()
        evaluation.annotate(self, positions: matches, count: matchCount, of: members.count)
      }
      return evaluation.conclude(self, since: failures)
    }
  }
}

// MARK: - Helpers

extension Never: AnnotationValueConvertible {
  package var value: JSONValue { .null }

  package func merged(with other: Never) -> Never {}
}

extension OrderedSet: AnnotationValueConvertible where Element == JSONKey {
  package var value: JSONSchema.JSONValue {
    .array(self.map { .string($0.rawValue) })
  }

  package func merged(with other: OrderedSet<JSONKey>) -> OrderedSet<JSONKey> {
    self.union(other)
  }
}

extension Bool: AnnotationValueConvertible {
  package var value: JSONValue { .boolean(self) }

  package func merged(with other: Bool) -> Bool {
    self || other
  }
}

extension CompiledSchema {
  /// The schema itself, unless it stands in for a value that isn't a valid schema.
  fileprivate func unlessInvalid(_ value: JSONValue) -> Unmanaged<CompiledSchema>? {
    switch value {
    case .boolean: .passUnretained(self)
    case .object: isBoolean ? nil : .passUnretained(self)
    default: nil
    }
  }
}

extension [CompiledSchema] {
  /// The schema that an element of `value` was compiled to. If any of them wasn't valid, the
  /// positions don't match.
  fileprivate func element(
    at member: JSONPointer.Component?,
    of value: JSONValue
  ) -> Unmanaged<CompiledSchema>? {
    guard let index = member?.arrayIndex, indices.contains(index),
      case .array(let elements) = value, elements.count == count
    else { return nil }
    return withBorrowedElement(at: index) { .passUnretained($0) }
  }
}
