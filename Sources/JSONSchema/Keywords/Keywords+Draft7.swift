import Foundation

extension Keywords {
  /// Keywords whose draft 7 meaning differs from, or was removed in, draft 2020-12.
  package enum Draft7 {}
}

extension Keywords.Draft7 {
  /// https://json-schema.org/draft-07/draft-handrews-json-schema-01#rfc.section.8.2
  ///
  /// Unlike draft 2020-12, a fragment declares a plain-name anchor, so `"#foo"` only names its
  /// schema and keeps the parent's base URI.
  package final class Identifier: IdentifierKeyword {
    package static let name = "$id"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }

    static func declareResource(
      _ value: JSONValue,
      at position: SchemaPosition,
      in base: SchemaResource,
      context: Context
    ) -> SchemaResource? {
      guard let string = value.string,
        let url = URL(string: string, relativeTo: base.uri)?.absoluteURL
      else { return nil }

      var resource: SchemaResource?
      if !string.hasPrefix("#") {
        let uri = url.withoutFragment ?? url
        context.registerIdentifier(
          uri,
          location: .init(document: base.url, pointer: position.pointer)
        )
        resource = SchemaResource(uri: uri)
      }

      if let name = url.fragment, !name.isEmpty,
        let anchor = (resource ?? base).location(ofAnchor: name)
      {
        context.registerAnchor(anchor, named: name, at: position.pointer)
      }
      return resource
    }
  }

  /// https://json-schema.org/draft-07/draft-handrews-json-schema-validation-01#rfc.section.9
  package final class Definitions: DefinitionsKeyword {
    package static let name = "definitions"

    package let value: JSONValue
    package let context: KeywordContext
    let definitions = LockIsolated<[JSONKey: CompiledSchema]>([:])

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }
  }

  /// Not a draft 7 keyword, but many draft 7 schemas reference `#/$defs/...`. Reserving the name
  /// keeps those targets when a schema is encoded or decoded.
  package final class Defs: ReservedKeyword {
    package static let name = "$defs"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }
  }

  /// https://json-schema.org/draft-07/draft-handrews-json-schema-validation-01#rfc.section.6.4.1
  ///
  /// A schema value applies to every item; an array value applies its schemas by position and
  /// leaves the remaining items to `additionalItems`.
  package final class Items: ApplicatorKeyword, DefinedAnnotatingKeyword, SubschemaContainer {
    package static let name = "items"

    package let value: JSONValue
    package let context: KeywordContext

    /// The only one applies to every item unless they are positional.
    private let subschemas: [CompiledSchema]
    private let isPositional: Bool

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      if case .array = value {
        self.subschemas = context.compileElements(value, of: Self.name)
        self.isPositional = true
      } else {
        self.subschemas = [context.compileValue(value, of: Self.name)]
        self.isPositional = false
      }
    }

    func subschema(at member: JSONPointer.Component?) -> Unmanaged<CompiledSchema>? {
      if isPositional { return subschemas.element(at: member, of: value) }
      return member == nil ? subschemas[0].unlessInvalid(value) : nil
    }

    package typealias AnnotationValue = Keywords.PrefixItems.AnnotationValue

    package func evaluate(
      _ instance: JSONValue,
      beside siblings: inout SiblingResults,
      in evaluation: inout Evaluation
    ) -> Evaluation.Outcome {
      guard case .array(let elements) = instance else { return .valid }
      let count = isPositional ? min(elements.count, subschemas.count) : elements.count
      guard count > 0 else { return .valid }

      // `additionalItems` validates the rest even when one of these fails.
      siblings.prefixItemCount = count
      let failures = evaluation.failureCount
      for index in 0 ..< count {
        let outcome = subschemas.withBorrowedElement(at: isPositional ? index : 0) {
          evaluation.apply($0, to: elements[index], at: index)
        }
        if outcome != .valid,
          let result = evaluation.settle(self, after: outcome, since: failures)
        {
          return result
        }
      }

      evaluation.annotate(
        self,
        count == elements.count ? .all : .first(Int32(truncatingIfNeeded: count))
      )
      return evaluation.conclude(self, since: failures)
    }

    func annotationValue(
      _ value: EvaluationLog.Annotation.Value,
      of instance: JSONValue,
      in log: EvaluationLog
    ) -> AnnotationValue {
      if case .first(let count) = value { .largestIndex(Int(count) - 1) } else { .everyIndex }
    }
  }

  /// https://json-schema.org/draft-07/draft-handrews-json-schema-validation-01#rfc.section.6.4.2
  ///
  /// Applies only to items after those matched by an array-valued sibling `items`.
  package final class AdditionalItems: ApplicatorKeyword, DefinedAnnotatingKeyword,
    SubschemaContainer
  {
    package static let name = "additionalItems"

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
      guard case .array(let elements) = instance, siblings.prefixItemCount > 0,
        siblings.prefixItemCount < elements.count
      else { return .valid }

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

      evaluation.annotate(self, .all)
      return .valid
    }
  }

  /// https://json-schema.org/draft-07/draft-handrews-json-schema-validation-01#rfc.section.6.5.7
  ///
  /// Draft 2020-12 splits this keyword into `dependentRequired` and `dependentSchemas`.
  package final class Dependencies: ApplicatorKeyword, SubschemaContainer {
    package static let name = "dependencies"
    package static let appliesInPlace = true

    package let value: JSONValue
    package let context: KeywordContext

    private struct Requirement: Sendable {
      let name: JSONKey
      /// The property that it is required with.
      let condition: JSONKey

      var issue: ValidationIssue {
        .missingDependentProperty(key: name.rawValue, dependentOn: condition.rawValue)
      }
    }

    /// The properties in all array values.
    private let requirements: [Requirement]
    /// The names of all schema values, in the order that errors are reported in.
    private let names: ContiguousArray<JSONKey>
    private let subschemas: [CompiledSchema]

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.requirements = (value.object ?? [:])
        .flatMap { condition, names in
          (names.array ?? [])
            .compactMap {
              $0.string.map { Requirement(name: JSONKey($0), condition: condition) }
            }
        }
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
      var missing: [Int] = []
      // A schema may list a name twice.
      var messages: Set<String> = []
      for (index, requirement) in requirements.enumerated()
      where members.keys.contains(requirement.condition)
        && !members.keys.contains(requirement.name)
      {
        missing.append(index)
        if evaluation.isRecording,
          !messages.insert(requirement.issue.description).inserted
        {
          continue
        }
        let outcome = evaluation.fail(self, detail: index + 1)
        if let result = evaluation.settle(self, after: outcome, since: failures) { return result }
      }
      let missingCount = evaluation.failureCount - failures

      for index in names.indices where members.keys.contains(names[index]) {
        let outcome = subschemas.withBorrowedElement(at: index) {
          evaluation.apply($0, to: instance)
        }
        if outcome != .valid,
          let result = evaluation.settle(self, after: outcome, since: failures)
        {
          return result
        }
      }

      // A single missing property doesn't need an error around it that says the same.
      if missing.count == 1, evaluation.failureCount - failures == missingCount {
        evaluation.discardFailures(since: failures)
        return evaluation.fail(self, requirements[missing[0]].issue)
      }
      return evaluation.conclude(self, since: failures)
    }

    /// The detail is the position of a requirement, starting with 1, unless the whole keyword
    /// failed.
    func issue(with instance: JSONValue, detail: Int) -> ValidationIssue {
      detail > 0
        ? requirements[detail - 1].issue : .keywordFailure(keyword: Self.name, errors: [])
    }

    func errorLocation(for reason: EvaluationLog.Failure.Reason) -> KeywordContext.Location {
      if case .described(let detail) = reason, detail > 0 {
        return context.annotationLocation(of: self, named: Self.name)
      }
      return context.errorLocation(of: self, named: Self.name)
    }
  }
}
