import Foundation
import JSONSchema
import Testing

struct ValidatorAPIContractTests {
  @Test func textInputsAreDistinctFromLiteralValuesAndPreservePrecision() throws {
    let validator = try Validator.compile(
      schemaText: #"{"type":"integer","minimum":9007199254740993}"#
    )
    #expect(!validator.isValid("9007199254740993"))
    #expect(try validator.isValid(instanceText: "9007199254740993"))
    #expect(try !validator.isValid(instanceText: "9007199254740992"))
    #expect(try !validator.isValid(instanceText: #""9007199254740993""#))
    let raw = try JSONValue.parse("9007199254740993")
    #expect(try validator.validate(instanceText: "9007199254740993") == validator.validate(raw))
    #expect(throws: JSONParseError.self) { try validator.isValid(instanceText: "{") }
    #expect(throws: JSONParseError.self) { try validator.validate(instanceText: "{") }
    #expect(throws: JSONParseError.self) {
      try validator.validate(instanceText: "{", output: .basic)
    }
  }

  @Test func textDiagnosticsPreserveInstanceLocationAndOutputLevels() throws {
    let validator = try Validator.compile(
      schemaText: #"{"properties":{"name":{"type":"string"}},"required":["name"]}"#
    )
    let instance = #"{"name":1}"#
    let raw = try JSONValue.parse(instance)
    let location: JSONPointer = "/payload"
    let result = try validator.validate(instanceText: instance, at: location)
    #expect(!result.isValid)
    #expect(result.isEvaluationComplete)
    #expect(result.instanceLocation == location)
    #expect(result == validator.validate(raw, at: location))
    for output: ValidationOutputConfiguration in [.flag, .basic, .detailed, .verbose] {
      #expect(
        try validator.validate(instanceText: instance, at: location, output: output)
          == validator.validate(raw, at: location, output: output)
      )
    }
  }

  @Test func preparationAndEvaluationHaveDifferentFailureContracts() throws {
    #expect(throws: JSONParseError.self) { try Validator.compile(schemaText: "{") }
    #expect(throws: SchemaIssue.schemaShouldBeBooleanOrObject) { try Validator.compile(42) }
    #expect(throws: SchemaIssue.schemaShouldBeBooleanOrObject) {
      try Validator.compile(schemaText: "42")
    }

    let validator = try Validator.compile(["type": "integer"])
    let mismatch = validator.validate("text")
    #expect(!mismatch.isValid)
    #expect(mismatch.isEvaluationComplete)
    #expect(!validator.isValid("text"))

    let loop = try Validator.compile(schemaText: ##"{"$ref":"#"}"##)
    let incomplete = loop.validate(42)
    #expect(!incomplete.isValid)
    #expect(!incomplete.isEvaluationComplete)
    #expect(incomplete.evaluationErrors?.isEmpty == false)
    #expect(!loop.isValid(42))
  }

  @Test func unsupportedRootVocabularyFailsPreparation() {
    let meta = "https://example.test/meta"
    let custom = "https://example.test/unsupported"
    #expect(throws: SchemaIssue.unsupportedRequiredVocabulary(custom)) {
      try Validator.compile(
        ["$schema": .string(meta), "type": "string"],
        remoteSchemas: [meta: ["$vocabulary": [custom: true]]]
      )
    }
  }

  @Test func schemaCheckingRemainsExplicit() throws {
    // A syntactically valid schema object can compile even though a keyword's
    // value fails the dialect's meta-schema.
    let malformedKeyword = try Validator.compile(["type": "not-a-json-type"])
    #expect(try !malformedKeyword.validateAgainstMetaSchema().isValid)
    let valid = try Validator.compile(["type": "integer"])
    #expect(try valid.validateAgainstMetaSchema().isValid)
  }

  @Test func recognizedRootDialectOverridesFallback() throws {
    let text = ##"""
      {"$schema":"http://json-schema.org/draft-07/schema#",
       "definitions":{"entry":{"type":"integer"}},
       "$ref":"#/definitions/entry","maximum":0}
      """##
    let declared = try Validator.compile(schemaText: text, dialect: .draft2020_12)
    #expect(declared.isValid(1))
    #expect(declared.validate(1).isValid)
    #expect(!declared.isValid("text"))

    let withoutDeclaration = ##"""
      {"definitions":{"entry":{"type":"integer"}},
       "$ref":"#/definitions/entry","maximum":0}
      """##
    let draft7 = try Validator.compile(schemaText: withoutDeclaration, dialect: .draft7)
    let draft2020 = try Validator.compile(schemaText: withoutDeclaration)
    #expect(draft7.isValid(1))
    #expect(!draft2020.isValid(1))
  }

  @Test func duplicateFormatNamesThrowInsteadOfTrapping() throws {
    let email = try #require(DefaultFormatValidators.all.first { $0.formatName == "email" })
    #expect(throws: SchemaIssue.duplicateFormatName("email")) {
      try Validator.compile(
        true,
        formatValidators: [email, email]
      )
    }
    let withoutAssertion = try Validator.compile(["type": "string", "format": "email"])
    let withAssertion = try Validator.compile(
      ["type": "string", "format": "email"],
      formatValidators: [email]
    )
    #expect(withoutAssertion.isValid("not-an-email"))
    #expect(!withAssertion.isValid("not-an-email"))
  }

  @Test func suppliedDocumentsAreIndependentOfLaterInputMutations() throws {
    let url = "https://example.test/document"
    var documents: [String: JSONValue] = [url: ["type": "string"]]
    let validator = try Validator.compile(
      ["$ref": .string(url)],
      remoteSchemas: documents
    )
    documents[url] = ["type": "integer"]
    #expect(validator.isValid("value"))
    #expect(!validator.isValid(1))
  }

  private actor Recorder {
    private var requests: [URL] = []
    func record(_ url: URL) { requests.append(url) }
    var count: Int { requests.count }
  }

  @Test func invalidAsyncInputsDoNotRetrieveDocuments() async throws {
    let email = try #require(DefaultFormatValidators.all.first { $0.formatName == "email" })
    let url = URL(string: "https://example.test/document")!
    let recorder = Recorder()
    await #expect(throws: JSONParseError.self) {
      try await Validator.compile(schemaText: "{", retrieving: [url]) { url in
        await recorder.record(url)
        return true
      }
    }
    await #expect(throws: SchemaIssue.schemaShouldBeBooleanOrObject) {
      try await Validator.compile(schemaText: "42", retrieving: [url]) { url in
        await recorder.record(url)
        return true
      }
    }
    await #expect(throws: SchemaIssue.duplicateFormatName("email")) {
      try await Validator.compile(
        true,
        formatValidators: [email, email],
        retrieving: [url]
      ) { url in
        await recorder.record(url)
        return true
      }
    }
    #expect(await recorder.count == 0)
  }

  @Test func asyncTextPreparationReturnsTheSameSynchronousValidator() async throws {
    let document = URL(string: "https://example.test/remote")!
    let fragment = URL(string: "https://example.test/remote#/$defs/text")!
    let recorder = Recorder()
    let validator = try await Validator.compile(
      schemaText: ##"{"$ref":"https://example.test/remote#/$defs/text"}"##,
      retrieving: [document, fragment]
    ) { url in
      await recorder.record(url)
      #expect(url == document)
      return ["$defs": ["text": ["type": "string"]]]
    }
    #expect(try validator.isValid(instanceText: #""ok""#))
    #expect(try !validator.validate(instanceText: "42").isValid)
    #expect(try validator.validate(instanceText: "42", output: .flag) == false)
    #expect(await recorder.count == 1)
  }

  @Test func retrievalDoesNotDiscoverTransitiveReferences() async throws {
    let document = URL(string: "https://example.test/remote")!
    let recorder = Recorder()
    let validator = try await Validator.compile(
      ["$ref": .string(document.absoluteString)],
      retrieving: [document]
    ) { url in
      await recorder.record(url)
      #expect(url == document)
      return ["$ref": "https://example.test/not-selected"]
    }
    #expect(!validator.validate(1).isValid)
    #expect(await recorder.count == 1)
  }
}
