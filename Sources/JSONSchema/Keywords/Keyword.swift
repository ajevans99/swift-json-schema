import Foundation

public typealias KeywordIdentifier = String

package protocol Keyword: AnyObject, Sendable {
  /// The name of the keyword, such as `type` or `minLength`.
  static var name: KeywordIdentifier { get }

  /// The vocabulary URI that defines this keyword.
  static var vocabulary: String { get }

  /// Whether the keyword applies another schema to the instance itself, not only to its members
  /// or elements.
  static var appliesInPlace: Bool { get }

  var value: JSONValue { get }
  var context: KeywordContext { get }

  var role: KeywordRole { get }

  init(value: JSONValue, context: KeywordContext)

  /// Makes anything that the keyword declares known, so that references can find it.
  func register()

  /// Evaluates the keyword and leaves its annotations and failures in the evaluation. The
  /// siblings are what the keywords before this one in the same schema object found out.
  func evaluate(
    _ instance: JSONValue,
    beside siblings: inout SiblingResults,
    in evaluation: inout Evaluation
  ) -> Evaluation.Outcome
}

extension Keyword {
  package static var appliesInPlace: Bool { false }
  package var role: KeywordRole { .informative }
  package func register() {}

  package func evaluate(
    _ instance: JSONValue,
    beside siblings: inout SiblingResults,
    in evaluation: inout Evaluation
  ) -> Evaluation.Outcome { .valid }
}

/// How a keyword affects whether an instance is valid.
package enum KeywordRole {
  /// It doesn't.
  case informative
  /// It only looks at the instance, and it always has an outcome.
  case check(any InstanceCheck)
  /// It depends on other schemas or keywords, or it has risks. Those of the schemas inside it are
  /// already known.
  case other(EvaluationRisks)
}

package protocol InstanceCheck: AnyObject, Sendable {
  func accepts(_ instance: JSONValue) -> Bool
}

/// What may keep an evaluation of a schema from having an outcome.
package struct EvaluationRisks: OptionSet, Sendable {
  package let rawValue: UInt8

  package init(rawValue: UInt8) { self.rawValue = rawValue }

  /// References, which may lead in circles or to schemas with other risks.
  static let references = EvaluationRisks(rawValue: 1)
  /// Keywords that can't be evaluated, at least for some instances.
  static let keywords = EvaluationRisks(rawValue: 2)
}

/// A keyword whose value contains schemas that are compiled along with it.
protocol SubschemaContainer: Keyword {
  /// Returns a compiled schema that is a member or element of the value, or the value itself if
  /// there is no member. Invalid schemas and any that the keyword can't find are `nil`.
  ///
  /// The keyword keeps the schema alive.
  func subschema(at member: JSONPointer.Component?) -> Unmanaged<CompiledSchema>?
}

extension FailureSource where Self: Keyword {
  /// By default, a keyword fails because of its subschemas.
  func issue(with instance: JSONValue, detail: Int) -> ValidationIssue {
    .keywordFailure(keyword: Self.name, errors: [])
  }

  func makeError(
    _ failure: EvaluationLog.Failure,
    at instanceLocation: InstanceLocations.Location,
    through reference: FollowedReference?,
    causes: (FollowedReference?) -> [ValidationError]
  ) -> ValidationError {
    let issue: ValidationIssue
    switch failure.reason {
    case .described(let detail):
      issue = self.issue(with: instanceLocation.instance, detail: Int(detail))
    case .issue(let recorded): issue = recorded
    case .incomplete: issue = .evaluationFailed(errors: [])
    case .referenceLoop:
      let location = context.annotationLocation(of: self, named: Self.name)
      return ValidationError(
        keyword: Self.name,
        message:
          "Cannot evaluate '\(Self.name)': '\(value.string ?? "")' is an infinite reference loop",
        keywordLocation: reference.location(of: location.pointer),
        absoluteKeywordLocation: location.url,
        instanceLocation: instanceLocation.pointer
      )
    }

    let location = context.errorLocation(of: self, named: Self.name)
    let pointer = reference.location(of: location.pointer)
    let lastReference =
      failure.target.map {
        FollowedReference(location: pointer, target: $0.takeUnretainedValue().location)
      } ?? reference
    return issue.adding(causes: causes(lastReference))
      .makeValidationError(
        keyword: Self.name,
        keywordLocation: pointer,
        absoluteKeywordLocation: location.url,
        instanceLocation: instanceLocation.pointer
      )
  }
}
