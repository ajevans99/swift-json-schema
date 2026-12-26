import Foundation

public struct ValidationResult: Sendable, Encodable, Equatable {
  public let isValid: Bool
  public let keywordLocation: JSONPointer
  public let absoluteKeywordLocation: URL?
  public let instanceLocation: JSONPointer
  public let errors: [ValidationError]?
  /// Operational failures that prevented evaluation, rather than ordinary constraint mismatches.
  ///
  /// Examples are arithmetic that exceeds a resource limit and a `$ref` that leads back to itself
  /// without moving into the instance.
  public let evaluationErrors: [ValidationError]?
  public let annotations: [AnyAnnotation]?

  /// Incomplete evaluations always have `isValid == false` and cannot be negated into a match.
  public var isEvaluationComplete: Bool { evaluationErrors?.isEmpty ?? true }

  init(
    valid: Bool,
    keywordLocation: JSONPointer,
    absoluteKeywordLocation: URL? = nil,
    instanceLocation: JSONPointer,
    errors: [ValidationError]? = nil,
    evaluationErrors: [ValidationError]? = nil,
    annotations: [AnyAnnotation]? = nil
  ) {
    self.isValid = valid && (evaluationErrors?.isEmpty ?? true)
    self.keywordLocation = keywordLocation
    self.absoluteKeywordLocation = absoluteKeywordLocation
    self.instanceLocation = instanceLocation
    self.errors = errors
    self.evaluationErrors = evaluationErrors
    self.annotations = annotations
  }

  enum CodingKeys: String, CodingKey {
    case isValid = "valid"
    case keywordLocation
    case absoluteKeywordLocation
    case instanceLocation
    case errors
    case evaluationErrors
    case annotations
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(isValid, forKey: .isValid)
    try container.encode(keywordLocation, forKey: .keywordLocation)
    try container.encodeIfPresent(absoluteKeywordLocation, forKey: .absoluteKeywordLocation)
    try container.encode(instanceLocation, forKey: .instanceLocation)
    try container.encodeIfPresent(errors, forKey: .errors)
    try container.encodeIfPresent(evaluationErrors, forKey: .evaluationErrors)
    try container.encodeIfPresent(
      annotations?.map { AnyAnnotationWrapper(annotation: $0) },
      forKey: .annotations
    )
  }

  public static func == (lhs: ValidationResult, rhs: ValidationResult) -> Bool {
    lhs.isValid == rhs.isValid
      && lhs.keywordLocation == rhs.keywordLocation
      && lhs.absoluteKeywordLocation == rhs.absoluteKeywordLocation
      && lhs.instanceLocation == rhs.instanceLocation
      && lhs.errors == rhs.errors
      && lhs.evaluationErrors == rhs.evaluationErrors
  }

  func requiringComplete() throws(ValidationIssue) -> Self {
    if let evaluationErrors, !evaluationErrors.isEmpty {
      throw .evaluationFailed(errors: evaluationErrors)
    }
    return self
  }
}

public struct ValidationError: Sendable, Codable, Equatable {
  public let keyword: String
  public let message: String
  public let keywordLocation: JSONPointer
  public let absoluteKeywordLocation: URL?
  public let instanceLocation: JSONPointer
  public let errors: [ValidationError]?  // For nested errors

  init(
    keyword: String,
    message: String,
    keywordLocation: JSONPointer,
    absoluteKeywordLocation: URL? = nil,
    instanceLocation: JSONPointer,
    errors: [ValidationError]? = nil
  ) {
    self.keyword = keyword
    self.message = message
    self.keywordLocation = keywordLocation
    self.absoluteKeywordLocation = absoluteKeywordLocation
    self.instanceLocation = instanceLocation
    self.errors = errors
  }
}

public struct AnyAnnotationWrapper: Sendable, Encodable {
  let annotation: AnyAnnotation

  enum CodingKeys: String, CodingKey {
    case keywordLocation
    case absoluteKeywordLocation
    case instanceLocation
    case annotation
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(annotation.schemaLocation, forKey: .keywordLocation)
    try container.encodeIfPresent(
      annotation.absoluteSchemaLocation,
      forKey: .absoluteKeywordLocation
    )
    try container.encode(annotation.instanceLocation, forKey: .instanceLocation)
    try container.encode(annotation.jsonValue, forKey: .annotation)
  }
}

extension ValidationError {
  /// Returns a copy of the error whose `keywordLocation` is rewritten so it appears
  /// underneath a referencing keyword (for example `$ref`).
  ///
  /// - Parameters:
  ///   - prefix: The pointer belonging to the referencing keyword that should prefix the error.
  ///   - base: The pointer at which the referenced schema begins; segments before this base are removed.
  /// - Returns: A cloned `ValidationError` whose `keywordLocation` (and any nested child errors)
  ///   are rebased beneath the referencing keyword while preserving absolute locations.
  func prefixedKeywordLocation(
    with prefix: JSONPointer,
    removingBase base: JSONPointer
  ) -> ValidationError {
    let relativePointer = keywordLocation.relative(toBase: base)
    let newKeywordLocation = prefix.appending(pointer: relativePointer)
    let prefixedChildren = errors?
      .map {
        $0.prefixedKeywordLocation(with: prefix, removingBase: base)
      }

    return ValidationError(
      keyword: keyword,
      message: message,
      keywordLocation: newKeywordLocation,
      absoluteKeywordLocation: absoluteKeywordLocation,
      instanceLocation: instanceLocation,
      errors: prefixedChildren
    )
  }
}
