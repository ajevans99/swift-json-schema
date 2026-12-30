import Foundation

/// A reusable, immutable constraint for scalar assertions whose outcomes are
/// independent of annotations, reference scope and operational errors.
///
/// The keyword and the fast decision graph use the same predicate. The
/// keyword remains responsible for mapping a failure to its exact diagnostic.
enum PreparedAssertion: Sendable {
  case types([JSONType])
  case constant(JSONValue)
  case enumeration([JSONValue], index: Set<JSONValue>?)
  case minimum(NumberBound, exclusive: Bool)
  case maximum(NumberBound, exclusive: Bool)

  func accepts(_ input: JSONValue) -> Bool {
    switch self {
    case .types(let types):
      let instanceType = input.primitive
      return types.contains { type in
        type.matches(instanceType: instanceType)
          || (type == .integer && input.isMathematicalInteger)
      }
    case .constant(let expected):
      return input == expected
    case .enumeration(let values, let index):
      if let index {
        return values.first == input || index.contains(input)
      }
      return values.contains(input)
    case .minimum(let bound, let exclusive):
      guard let number = input.numberLiteral else { return true }
      let order = bound.order(of: number)
      return exclusive ? order == .orderedDescending : order != .orderedAscending
    case .maximum(let bound, let exclusive):
      guard let number = input.numberLiteral else { return true }
      let order = bound.order(of: number)
      return exclusive ? order == .orderedAscending : order != .orderedDescending
    }
  }
}

/// Exposes exactly the prepared state already owned by the keyword. A nil
/// instruction means that the full evaluator must handle the schema shape.
protocol PreparedAssertionKeyword: ValidationKeyword {
  var decisionAssertion: PreparedAssertion? { get }
}
