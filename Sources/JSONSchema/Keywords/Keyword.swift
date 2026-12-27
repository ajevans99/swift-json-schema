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
  var errorKeyword: KeywordIdentifier { Self.name }

  func errorLocation(for reason: EvaluationLog.Failure.Reason) -> KeywordContext.Location {
    if case .referenceLoop = reason {
      return context.annotationLocation(of: self, named: Self.name)
    }
    return context.errorLocation(of: self, named: Self.name)
  }

  /// By default, a keyword fails because of its subschemas.
  func issue(with instance: JSONValue, detail: Int) -> ValidationIssue {
    .keywordFailure(keyword: Self.name, errors: [])
  }

  func describe(
    _ reason: EvaluationLog.Failure.Reason,
    of instance: JSONValue,
    causes: [ValidationError]
  ) -> (message: String, errors: [ValidationError]?) {
    let issue: ValidationIssue
    switch reason {
    case .described(let detail): issue = self.issue(with: instance, detail: Int(detail))
    case .issue(let recorded): issue = recorded
    case .incomplete: issue = .evaluationFailed(errors: [])
    case .referenceLoop:
      return (
        "Cannot evaluate '\(Self.name)': '\(value.string ?? "")' is an infinite reference loop", nil
      )
    }
    return issue.adding(causes: causes).errorContents
  }
}
