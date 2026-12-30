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
  case count(PreparedCount)
  case required([JSONKey])
  case uniqueItems(Bool)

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
    case .count(let count):
      return count.accepts(input)
    case .uniqueItems(let required):
      guard required, let array = input.array else { return true }
      return Set(array).count == array.count
    case .required(let keys):
      guard let object = input.object else { return true }
      return keys.allSatisfy { object[$0] != nil }
    }
  }
}

/// A validated length/size constraint. The common representable bound is
/// compared as an Int; larger exact literals retain full precision for the
/// complete evaluator, and are not admitted to the fast decision subset.
struct PreparedCount: Sendable {
  enum Target: Sendable {
    case stringLength
    case itemCount
    case propertyCount
  }

  let bound: JSONNumberLiteral
  private let integerBound: Int?
  private let target: Target
  private let minimum: Bool

  init?(value: JSONValue, target: Target, minimum: Bool) {
    guard let bound = value.numberLiteral, bound.isInteger, bound >= JSONNumberLiteral(0) else {
      return nil
    }
    self.bound = bound
    self.integerBound = try? bound.integerValue()
    self.target = target
    self.minimum = minimum
  }

  var decisionAssertion: PreparedAssertion? {
    integerBound == nil ? nil : .count(self)
  }

  func accepts(_ input: JSONValue) -> Bool {
    let count: Int? =
      switch target {
      case .stringLength: input.string?.unicodeScalars.count
      case .itemCount: input.array?.count
      case .propertyCount: input.object?.count
      }
    return count.map { accepts($0) } ?? true
  }

  func accepts(_ count: Int) -> Bool {
    if let integerBound {
      return minimum ? count >= integerBound : count <= integerBound
    }
    let literal = JSONNumberLiteral(count)
    return minimum ? literal >= bound : literal <= bound
  }
}

/// Exposes exactly the prepared state already owned by the keyword. A nil
/// instruction means that the full evaluator must handle the schema shape.
protocol PreparedAssertionKeyword: ValidationKeyword {
  var decisionAssertion: PreparedAssertion? { get }
}
