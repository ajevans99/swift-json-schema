import Foundation
import JSONSchema
import Testing

struct AsyncValidatorPreparationTests {
  private actor Recorder {
    private var requests: [URL] = []
    func record(_ url: URL) { requests.append(url) }
    var count: Int { requests.count }
  }

  private enum RetrievalError: Error, Equatable { case unavailable }

  @Test func explicitDocumentsAreRetrievedOnceAndValidationDoesNotRetrieve() async throws {
    let url = URL(string: "https://example.test/remote")!
    let supplied = URL(string: "https://example.test/supplied")!
    let recorder = Recorder()
    let validator = try await Validator.compile(
      [
        "properties": [
          "a": ["$ref": .string(url.absoluteString)],
          "b": ["$ref": .string(supplied.absoluteString)],
        ]
      ],
      remoteSchemas: [supplied.absoluteString: ["type": "integer"]],
      retrieving: [url, URL(string: "https://example.test/remote#anchor")!, supplied]
    ) { requested in
      await recorder.record(requested)
      #expect(requested == url)
      return ["type": "string"]
    }
    #expect(validator.isValid(["a": "text", "b": 1]))
    #expect(!validator.isValid(["a": 1, "b": 1]))
    #expect(await recorder.count == 1)
  }

  @Test func retrievalFailureIsNotSilentlyIgnored() async {
    let url = URL(string: "https://example.test/missing")!
    await #expect(throws: RetrievalError.unavailable) {
      _ = try await Validator.compile(true, retrieving: [url]) { _ in
        throw RetrievalError.unavailable
      }
    }
  }
}
