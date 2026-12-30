import Testing

@testable import JSONSchema

struct BranchOperatorTests {
  @Test func completeModeVisitsAllBranchesAndPureModeCanShortCircuit() {
    for operation in [BranchOperator.all, .any, .one] {
      let branches = [true, false, true, false]
      var completeVisits = 0
      let complete = operation.evaluate(branches, mode: .complete) { matched in
        completeVisits += 1
        return matched
      }
      var pureVisits = 0
      let pure = operation.evaluate(branches, mode: .pureDecision) { matched in
        pureVisits += 1
        return matched
      }
      #expect(complete == pure)
      #expect(completeVisits == branches.count)
      #expect(pureVisits < completeVisits)
    }
  }

  @Test func completeModeCannotHideAnOperationalFailureAfterAMatch() {
    enum Failure: Error { case incomplete }
    var visits = 0
    do {
      _ = try BranchOperator.any.evaluate([0, 1], mode: .complete) {
        (branch: Int) throws(Failure) in
        visits += 1
        if branch == 1 { throw .incomplete }
        return true
      }
      Issue.record("Incomplete branch was hidden")
    } catch {
      #expect(error == .incomplete)
      #expect(visits == 2)
    }
  }

  @Test func preparedCombinatorsKeepCompleteDiagnosticParity() throws {
    let validator = try Validator.compile(
      schemaText: ##"""
        {"allOf":[{"type":"integer"},{"minimum":0}],
         "anyOf":[{"maximum":3},{"minimum":6}],
         "oneOf":[{"maximum":2},{"minimum":7}]}
        """##
    )
    #expect(validator.hasPreparedDecisionPlan)
    for value in -1 ... 9 {
      let input = JSONValue.integer(value)
      let expected = (0 ... 2).contains(value) || value >= 7
      #expect(validator.isValid(input) == expected)
      #expect(validator.validate(input).isValid == expected)
    }
  }
}
