import Foundation
import Testing

@testable import JSONSchema

struct RealWorldDecisionPlanTests {
  @Test(arguments: [
    (
      ##"{"$schema":"http://json-schema.org/draft-07/schema#","$id":"https://example.test/sample.json","title":"Example","description":"Document","default":{"x":1},"examples":[{}],"type":"object","properties":{"x":{"type":"integer","description":"An integer"}},"additionalProperties":false}"##,
      #"{"x":1}"#, #"{"x":"bad"}"#
    ),
    (
      ##"{"$schema":"https://json-schema.org/draft/2020-12/schema","$id":"https://example.test/sample.json","$defs":{"a":{"type":"integer"}},"$ref":"#/$defs/a","minimum":2}"##,
      "2", "1"
    ),
    (
      ##"{"$schema":"http://json-schema.org/draft-07/schema#","$id":"https://example.test/sample.json","definitions":{"a":{"type":"integer","minimum":2}},"properties":{"x":{"$ref":"#/definitions/a","minimum":10}}}"##,
      #"{"x":2}"#, #"{"x":1}"#
    ),
    (
      ##"{"$schema":"http://json-schema.org/draft-07/schema#","$id":"https://example.test/ignored.json","definitions":{"a":{"type":"integer"}},"$ref":"#/definitions/a","minimum":10,"unknown":123}"##,
      "1", #""a""#
    ),
    (
      ##"{"$schema":"http://json-schema.org/draft-07/schema#","items":[{"type":"string"},{"type":"integer"}],"additionalItems":false}"##,
      #"["a",1]"#, #"["a",1,2]"#
    ),
    (
      ##"{"$schema":"http://json-schema.org/draft-07/schema#","items":{"type":"integer"},"additionalItems":false,"uniqueItems":true}"##,
      "[1,2]", "[1,1.0]"
    ),
    (
      ##"{"$schema":"http://json-schema.org/draft-07/schema#","dependencies":{"x":["y"],"z":{"properties":{"y":{"type":"integer"}}}}}"##,
      #"{"x":1,"y":2,"z":true}"#, #"{"x":1,"z":true}"#
    ),
    (
      ##"{"$schema":"http://json-schema.org/draft-07/schema#","if":{"properties":{"mode":{"const":"strict"}},"required":["mode"]},"then":{"required":["x"]},"else":{"required":["y"]}}"##,
      #"{"mode":"strict","x":1}"#, #"{"mode":"strict","y":2}"#
    ),
  ])
  func explicitDialectsAndRealWorldKeywordsUsePreparedInstructions(
    schema: String,
    valid: String,
    invalid: String
  ) throws {
    let validator = try Validator.compile(schemaText: schema)
    #expect(validator.hasPreparedDecisionPlan)
    #expect(try validator.isValid(instanceText: valid))
    for instance in [valid, invalid, "null", "{}", "[]", "true", "1"] {
      let detailed = try validator.validate(instanceText: instance)
      #expect(try validator.isValid(instanceText: instance) == detailed.isValid)
    }
    #expect(try !validator.isValid(instanceText: invalid))
    let legacy = try Schema(instance: schema)
    for instance in [valid, invalid] {
      #expect(
        try validator.validate(instanceText: instance).renderedOutput(level: .verbose)
          == legacy.validate(JSONValue.parse(instance)).renderedOutput(level: .verbose)
      )
    }
  }

  @Test(arguments: [
    ##"{"$schema":"https://example.test/custom","type":"integer"}"##,
    ##"{"$schema":"http://json-schema.org/draft-07/schema#","unknown":true}"##,
    ##"{"$schema":"http://json-schema.org/draft-07/schema#","title":123}"##,
    ##"{"$schema":"http://json-schema.org/draft-07/schema#","$id":"https://example.test/schema","definitions":{"a":{"$id":"https://example.test/schema","type":"integer"}},"properties":{"x":{"$ref":"#/definitions/a"}}}"##,
    ##"{"$schema":"http://json-schema.org/draft-07/schema#","properties":{"x":{"$id":"other","type":"integer"}}}"##,
    ##"{"$schema":"http://json-schema.org/draft-07/schema#","definitions":{"a":{"$ref":"#/definitions/a"}},"$ref":"#/definitions/a"}"##,
    ##"{"$schema":"http://json-schema.org/draft-07/schema#","definitions":{"a":{"$id":"#anchor","type":"integer"}},"$ref":"#anchor"}"##,
    ##"{"$schema":"http://json-schema.org/draft-07/schema#","definitions":{"a":{"type":"integer"}},"not":{"$ref":"#/definitions/missing"}}"##,
    ##"{"$schema":"http://json-schema.org/draft-07/schema#","not":{"if":{"$ref":"#/missing"},"then":false}}"##,
    ##"{"$schema":"http://json-schema.org/draft-07/schema#","items":[{"type":"string"},12],"additionalItems":false}"##,
  ])
  func unsupportedAndOperationalCasesStayOnCompleteEvaluator(schema: String) throws {
    let validator = try Validator.compile(schemaText: schema)
    #expect(!validator.hasPreparedDecisionPlan)
    for instance in ["null", "{}", "[]", "1", #"["a",1]"#] {
      #expect(
        try validator.isValid(instanceText: instance)
          == validator.validate(instanceText: instance).isValid
      )
    }
  }

  @Test func inertFormatNeedsAnEmptyRegistry() throws {
    let validator = try Validator.compile(
      schemaText: #"{"$schema":"http://json-schema.org/draft-07/schema#","format":"date-time"}"#
    )
    #expect(validator.hasPreparedDecisionPlan)
    #expect(validator.isValid("not a date"))
    #expect(validator.validate("not a date").isValid)
  }

  @Test func canonicalRootIdentityResolvesAbsoluteReference() throws {
    let validator = try Validator.compile(
      schemaText: ##"""
        {"$schema":"http://json-schema.org/draft-07/schema#","$id":"https://example.test/schema",
         "definitions":{"number":{"type":"integer"}},
         "properties":{"x":{"$ref":"https://example.test/schema#/definitions/number"}}}
        """##
    )
    #expect(validator.hasPreparedDecisionPlan)
    #expect(validator.isValid(["x": 1]))
    #expect(!validator.isValid(["x": "no"]))
    #expect(validator.validate(["x": 1]).isValid)
    #expect(!validator.validate(["x": "no"]).isValid)
  }

  @Test func ignoredDefinitionDoesNotNeedDecisionInstructions() throws {
    let validator = try Validator.compile(
      schemaText: ##"""
        {"$schema":"http://json-schema.org/draft-07/schema#",
         "definitions":{"number":{"type":"integer"},"unused":{"$ref":"#/definitions/unused"}},
         "properties":{"x":{"$ref":"#/definitions/number"}}}
        """##
    )
    #expect(validator.hasPreparedDecisionPlan)
    #expect(validator.isValid(["x": 1]))
    #expect(!validator.isValid(["x": "no"]))
  }

  @Test func configuredFormatsAreNotTreatedAsInert() throws {
    let validator = try Validator.compile(
      schemaText: #"{"$schema":"http://json-schema.org/draft-07/schema#","format":"date-time"}"#,
      formatValidators: [DateTimeFormatValidator()]
    )
    #expect(!validator.hasPreparedDecisionPlan)
    #expect(!validator.isValid("not a date"))
  }

  @Test func metadataStillAppearsInDetailedOutput() throws {
    let validator = try Validator.compile(
      schemaText: #"{"title":"A real title","description":"Text","default":0,"type":"integer"}"#
    )
    #expect(validator.hasPreparedDecisionPlan)
    let detailed = try validator.validate(1).renderedOutput(level: .verbose)
    #expect(try detailed.json().contains("A real title"))
    #expect(try detailed.json().contains("description"))
  }
}
