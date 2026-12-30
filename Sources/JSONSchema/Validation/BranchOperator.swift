/// Shared branch outcome and traversal rules for in-place combinators.
/// Complete evaluation never short-circuits, so the caller can collect
/// annotations, diagnostics and incomplete outcomes in traversal order.
/// Only a proven pure decision plan may select the short-circuiting mode.
enum BranchOperator: Sendable {
  case all
  case any
  case one

  enum Mode: Sendable {
    case complete
    case pureDecision
  }

  func evaluate<Branch, Failure: Error>(
    _ branches: [Branch],
    mode: Mode,
    operation: (Branch) throws(Failure) -> Bool
  ) throws(Failure) -> Bool {
    var matches = 0
    for branch in branches {
      let matched = try operation(branch)
      if matched { matches += 1 }

      if case .pureDecision = mode {
        switch self {
        case .all where !matched: return false
        case .any where matched: return true
        case .one where matches > 1: return false
        default: break
        }
      }
    }

    return switch self {
    case .all: matches == branches.count
    case .any: matches > 0
    case .one: matches == 1
    }
  }
}
