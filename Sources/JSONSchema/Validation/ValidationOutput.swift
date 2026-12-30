import Foundation
import OrderedCollections

public enum ValidationOutputLevel: Hashable, Sendable {
  case flag
  case basic
  case detailed
  case verbose
}

public struct ValidationOutputConfiguration: Sendable, Equatable {
  public var level: ValidationOutputLevel

  public init(level: ValidationOutputLevel) {
    self.level = level
  }

  /// Convenience for producing the spec's "flag" level output, which is a boolean result.
  public static let flag = ValidationOutputConfiguration(level: .flag)

  /// Convenience for producing the spec's "basic" level output, which is a single result object.
  public static let basic = ValidationOutputConfiguration(level: .basic)

  /// Convenience for producing the spec's "detailed" level output, which condenses the validation tree.
  public static let detailed = ValidationOutputConfiguration(level: .detailed)

  /// Convenience for producing the spec's "verbose" level output, which preserves the full validation tree.
  public static let verbose = ValidationOutputConfiguration(level: .verbose)
}

/// Renders the existing diagnostic tree directly into ordered JSON, avoiding a
/// second intermediate tree (and an additional condensed tree for detailed).
private enum ValidationOutputRenderer {
  static func render(_ result: ValidationResult, level: ValidationOutputLevel) -> JSONValue {
    if level == .flag { return .boolean(result.isValid) }
    let errors: [JSONValue]
    switch level {
    case .basic:
      var leaves: [JSONValue] = []
      appendLeaves(result.errors ?? [], to: &leaves)
      errors = leaves
    case .detailed, .verbose:
      errors = (result.errors ?? []).map { tree($0, condensed: level == .detailed) }
    case .flag:
      return .boolean(result.isValid)
    }
    let annotations = result.isValid ? (result.annotations ?? []) : []
    return unit(
      valid: result.isValid,
      keywordLocation: result.keywordLocation,
      absoluteKeywordLocation: result.absoluteKeywordLocation,
      instanceLocation: result.instanceLocation,
      error: !result.isValid && errors.isEmpty ? "Validation failed." : nil,
      errors: errors,
      annotations: annotations
    )
  }

  private static func appendLeaves(_ errors: [ValidationError], to leaves: inout [JSONValue]) {
    for error in errors {
      if let children = error.errors, !children.isEmpty {
        appendLeaves(children, to: &leaves)
      } else {
        leaves.append(leaf(error))
      }
    }
  }

  private static func tree(_ error: ValidationError, condensed: Bool) -> JSONValue {
    guard let children = error.errors, !children.isEmpty else { return leaf(error) }
    // Non-root branch units carry no local message or annotations. Detailed
    // output drops a branch with exactly one child, just as condense did.
    if condensed, children.count == 1 {
      return tree(children[0], condensed: true)
    }
    return unit(
      valid: false,
      keywordLocation: error.keywordLocation,
      absoluteKeywordLocation: error.absoluteKeywordLocation,
      instanceLocation: error.instanceLocation,
      error: nil,
      errors: children.map { tree($0, condensed: condensed) }
    )
  }

  private static func leaf(_ error: ValidationError) -> JSONValue {
    unit(
      valid: false,
      keywordLocation: error.keywordLocation,
      absoluteKeywordLocation: error.absoluteKeywordLocation,
      instanceLocation: error.instanceLocation,
      error: error.message
    )
  }

  private static func unit(
    valid: Bool,
    keywordLocation: JSONPointer,
    absoluteKeywordLocation: URL?,
    instanceLocation: JSONPointer,
    error: String?,
    errors: [JSONValue] = [],
    annotations: [AnyAnnotation] = []
  ) -> JSONValue {
    var object = JSONValue.Object()
    object["valid"] = .boolean(valid)
    object["keywordLocation"] = .string(keywordLocation.jsonPointerString)
    if let absoluteKeywordLocation {
      object["absoluteKeywordLocation"] = .string(absoluteKeywordLocation.absoluteString)
    }
    object["instanceLocation"] = .string(instanceLocation.jsonPointerString)
    if let error { object["error"] = .string(error) }
    if !errors.isEmpty { object["errors"] = .array(errors) }
    if !annotations.isEmpty {
      object["annotations"] = .array(annotations.map(\.annotationJSONValue))
    }
    return .object(object)
  }
}

extension ValidationResult {
  public func renderedOutput(level: ValidationOutputLevel) throws -> JSONValue {
    ValidationOutputRenderer.render(self, level: level)
  }

  public func renderedOutput(configuration: ValidationOutputConfiguration) throws -> JSONValue {
    try renderedOutput(level: configuration.level)
  }
}
