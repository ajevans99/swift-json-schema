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

  /// This keyword as one that takes part in evaluation, unless it only affects compilation.
  var evaluated: (any EvaluatedKeyword)? { get }

  init(value: JSONValue, context: KeywordContext)

  /// Makes anything that the keyword declares known, so that references can find it.
  func register()
}

extension Keyword {
  package static var appliesInPlace: Bool { false }
  package var evaluated: (any EvaluatedKeyword)? { nil }
  package func register() {}
}

/// A keyword whose value contains schemas that are compiled along with it.
protocol SubschemaContainer: Keyword {
  /// Returns a compiled schema that is a member or element of the value, or the value itself if
  /// there is no member. Invalid schemas and any that the keyword can't find are `nil`.
  func subschema(at member: JSONPointer.Component?) -> (any EvaluableSchema)?
}

/// A keyword that asserts or annotates something about an instance.
package protocol EvaluatedKeyword: Keyword {
  /// Evaluates the keyword and leaves its annotations and failures in the evaluation. The
  /// siblings are what the keywords before this one in the same schema object found out.
  func evaluate(
    _ instance: JSONValue,
    beside siblings: inout SiblingResults,
    in evaluation: inout Evaluation
  ) -> Evaluation.Outcome
}

extension EvaluatedKeyword {
  package var evaluated: (any EvaluatedKeyword)? { self }

  func makeError(
    _ failure: EvaluationLog.Failure,
    at instanceLocation: JSONPointer,
    causes: [ValidationError]
  ) -> ValidationError {
    switch failure.reason {
    case .issue(let issue):
      let location = context.errorLocation(of: Self.name)
      var causes = causes
      if let target = failure.target {
        let base = target.location
        causes = causes.map {
          $0.prefixedKeywordLocation(with: location.pointer, removingBase: base)
        }
      }
      return issue.adding(causes: causes)
        .makeValidationError(
          keyword: Self.name,
          keywordLocation: location.pointer,
          absoluteKeywordLocation: location.url,
          instanceLocation: instanceLocation
        )
    case .referenceLoop:
      let location = context.annotationLocation(of: Self.name)
      return ValidationError(
        keyword: Self.name,
        message:
          "Cannot evaluate '\(Self.name)': '\(value.string ?? "")' is an infinite reference loop",
        keywordLocation: location.pointer,
        absoluteKeywordLocation: location.url,
        instanceLocation: instanceLocation
      )
    }
  }
}
