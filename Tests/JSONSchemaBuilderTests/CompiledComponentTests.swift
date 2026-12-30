import JSONSchema
import JSONSchemaBuilder
import Testing

struct CompiledComponentTests {
  @Test func reusesDefinitionWithoutChangingTypedResults() throws {
    let component = JSONString().minLength(2)
    let compiled = try component.compile()
    #expect(try compiled.parseAndValidate("Ada") == "Ada")
    #expect(try compiled.parseAndValidate(instance: #""Grace""#) == "Grace")
    do {
      _ = try compiled.parseAndValidate("x")
      Issue.record("Expected a validation error")
    } catch let .validationFailed(result) {
      #expect(result == component.definition().validate("x"))
    } catch {
      Issue.record("Unexpected error: \(error)")
    }
    do {
      _ = try compiled.parseAndValidate(42)
      Issue.record("Expected combined parsing and validation errors")
    } catch let .parsingAndValidationFailed(errors, result) {
      #expect(!errors.isEmpty)
      #expect(!result.isValid)
    } catch {
      Issue.record("Unexpected error: \(error)")
    }
  }

  @Test func branchSelectionUsesTheCurrentEvaluation() throws {
    let component = JSONComposition.OneOf(into: String.self) {
      JSONString().minLength(5).map { $0.uppercased() }
      JSONString().maxLength(3).map { $0.lowercased() }
    }
    let compiled = try component.compile()
    #expect(try compiled.parseAndValidate("hello") == "HELLO")
    #expect(try compiled.parseAndValidate("HI") == "hi")
    #expect(try compiled.parseAndValidate("again") == "AGAIN")
    #expect(throws: ParseAndValidateIssue.self) {
      try compiled.parseAndValidate("four")
    }
  }

  @Test func sendableComponentsCanBeSharedAcrossStructuredTasks() async throws {
    let compiled = try JSONString().minLength(2).compile()
    await withTaskGroup(of: Bool.self) { group in
      for index in 0 ..< 32 {
        group.addTask {
          let value = "name\(index)"
          return (try? compiled.parseAndValidate(.string(value))) == value
        }
      }
      for await correct in group { #expect(correct) }
    }
  }
}
