import Foundation
import OrderedCollections
import OrderedJSON

extension ValidationResult {
  /// An ``OrderedJSON/JSONValue`` representation of this validation
  /// result, with field order matching the existing ``encode(to:)``
  /// contract: `valid`, `keywordLocation`, `absoluteKeywordLocation`,
  /// `instanceLocation`, `errors`, `evaluationErrors`, `annotations`.
  ///
  /// Lets callers serialize a result deterministically (via
  /// ``OrderedJSON/JSONValue/serialized(options:)``) without routing
  /// through `JSONEncoder` first. See issue #161.
  public var jsonValue: JSONValue {
    var dict = JSONValue.Object(minimumCapacity: 7)
    dict["valid"] = .boolean(isValid)
    dict["keywordLocation"] = .string(keywordLocation.jsonPointerString)
    if let absoluteKeywordLocation {
      dict["absoluteKeywordLocation"] = .string(absoluteKeywordLocation.absoluteString)
    }
    dict["instanceLocation"] = .string(instanceLocation.jsonPointerString)
    if let errors {
      dict["errors"] = .array(errors.map { $0.jsonValue })
    }
    if let evaluationErrors {
      dict["evaluationErrors"] = .array(evaluationErrors.map { $0.jsonValue })
    }
    if let annotationsJSONValue {
      dict["annotations"] = annotationsJSONValue
    }
    return .object(dict)
  }
}

extension ValidationError {
  /// JSON representation matching the existing ``encode(to:)`` contract.
  public var jsonValue: JSONValue {
    var dict = JSONValue.Object(minimumCapacity: 6)
    dict["keyword"] = .string(keyword)
    dict["message"] = .string(message)
    dict["keywordLocation"] = .string(keywordLocation.jsonPointerString)
    if let absoluteKeywordLocation {
      dict["absoluteKeywordLocation"] = .string(absoluteKeywordLocation.absoluteString)
    }
    dict["instanceLocation"] = .string(instanceLocation.jsonPointerString)
    if let errors {
      dict["errors"] = .array(errors.map { $0.jsonValue })
    }
    return .object(dict)
  }
}
