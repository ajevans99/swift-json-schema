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
}

extension Keyword {
  package static var appliesInPlace: Bool { false }
  package var evaluated: (any EvaluatedKeyword)? { nil }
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
      var causes = causes
      if let targetLocation = failure.targetLocation {
        causes = causes.map {
          $0.prefixedKeywordLocation(with: context.location, removingBase: targetLocation)
        }
      }
      return issue.adding(causes: causes)
        .makeValidationError(
          keyword: Self.name,
          keywordLocation: context.location,
          absoluteKeywordLocation: context.absoluteErrorLocation(),
          instanceLocation: instanceLocation
        )
    case .referenceLoop:
      return ValidationError(
        keyword: Self.name,
        message:
          "Cannot evaluate '\(Self.name)': '\(value.string ?? "")' is an infinite reference loop",
        keywordLocation: context.location,
        absoluteKeywordLocation: context.absoluteKeywordLocation(),
        instanceLocation: instanceLocation
      )
    }
  }
}

package struct KeywordContext {
  let location: JSONPointer
  let context: Context
  let uri: URL
  /// Shared by the keywords of one schema object, which also share `uri`.
  private let locations: SchemaCache?

  package init(
    location: JSONPointer = .init(),
    context: Context = .init(dialect: .draft2020_12),
    uri: URL = .init(fileURLWithPath: #file)
  ) {
    self.init(location: location, context: context, uri: uri, locations: nil)
  }

  init(location: JSONPointer, context: Context, uri: URL, locations: SchemaCache?) {
    self.location = location
    self.context = context
    self.uri = uri
    self.locations = locations
  }
}

extension KeywordContext {
  func absoluteKeywordLocation() -> URL? {
    guard let locations, case .key(let name)? = location.path.last else {
      return computeAbsoluteKeywordLocation(for: location)
    }
    return locations.keywordLocation(named: name.rawValue) {
      computeAbsoluteKeywordLocation(for: location)
    }
  }

  /// The absolute location that errors report, which has the full pointer from the root of the
  /// document even if the schema belongs to a resource inside it.
  func absoluteErrorLocation() -> URL? {
    guard let locations, case .key(let name)? = location.path.last else {
      return location.absoluteLocation(relativeTo: uri)
    }
    return locations.errorLocation(named: name.rawValue) {
      location.absoluteLocation(relativeTo: uri)
    }
  }

  private func computeAbsoluteKeywordLocation(for pointer: JSONPointer) -> URL? {
    let resource = uri.withoutFragment ?? uri
    let resourceRoot = context.identifierRegistry[resource]?.pointer ?? .init()
    return pointer.relative(toBase: resourceRoot).absoluteLocation(relativeTo: resource)
  }
}
