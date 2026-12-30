import Foundation
import JSONSchema
import Testing

struct ValidatorTests {
  @Test func reusableValidatorMatchesExistingDetailedOutput() throws {
    let text = #"""
      {"type":"object","required":["name"],
       "properties":{"name":{"type":"string","minLength":2}}}
      """#
    let original = try Schema(instance: text)
    let validator = try Validator.compile(schemaText: text)
    for instance: JSONValue in [["name": "Ada"], ["name": "x"], [:]] {
      let expected = original.validate(instance)
      #expect(validator.isValid(instance) == expected.isValid)
      for level: ValidationOutputLevel in [.flag, .basic, .detailed, .verbose] {
        let configuration = ValidationOutputConfiguration(level: level)
        #expect(
          try validator.validate(instance, output: configuration)
            == original.validate(instance, output: configuration)
        )
      }
    }
  }

  @Test func unresolvedReferencesAreDeferredUntilReached() throws {
    let validator = try Validator.compile(
      schemaText: #"{"properties":{"remote":{"$ref":"https://example.test/missing"}}}"#
    )
    #expect(validator.isValid([:]))
    let result = validator.validate(["remote": 1])
    #expect(!result.isValid)
    #expect(result.errors?.first?.errors?.first?.message.contains("Unable to resolve") == true)
    // Preserve the existing evaluator's classification for missing references.
    #expect(result.isEvaluationComplete)
    #expect(!validator.isValid(["remote": 1]))
  }

  @Test func isolatedRegistriesMayUseTheSameURI() throws {
    let text = #"{"$ref":"https://example.test/shared"}"#
    let first = try Validator.compile(
      schemaText: text,
      remoteSchemas: ["https://example.test/shared": ["type": "string"]]
    )
    let second = try Validator.compile(
      schemaText: text,
      remoteSchemas: ["https://example.test/shared": ["type": "integer"]]
    )
    #expect(first.isValid("text"))
    #expect(!first.isValid(42))
    #expect(second.isValid(42))
    #expect(!second.isValid("text"))
  }

  @Test func sharesOneValidatorAcrossStructuredTasks() async throws {
    let validator = try Validator.compile(
      schemaText: #"{"properties":{"name":{"type":"string"}},"required":["name"]}"#
    )
    await withTaskGroup(of: Bool.self) { group in
      for index in 0 ..< 32 {
        group.addTask {
          let valid = index.isMultiple(of: 2)
          let instance: JSONValue = valid ? ["name": "Ada"] : ["name": 1]
          return validator.isValid(instance) == valid
            && validator.validate(instance).isValid == valid
        }
      }
      for await correct in group { #expect(correct) }
    }
  }
}
