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

  private actor CancellationGate {
    private let arrivals: AsyncStream<URL>.Continuation
    private var active: [URL: AsyncStream<Void>.Continuation] = [:]
    private var started: [URL] = []
    private var finished: [URL] = []
    private var peak = 0

    init(arrivals: AsyncStream<URL>.Continuation) { self.arrivals = arrivals }

    func retrieve(_ url: URL) async throws -> JSONValue {
      let (stream, continuation) = AsyncStream<Void>.makeStream()
      active[url] = continuation
      started.append(url)
      peak = max(peak, active.count)
      arrivals.yield(url)
      defer {
        active[url] = nil
        finished.append(url)
      }
      // AsyncStream's iterator is cancellation-aware. No timing-based sleeps.
      for await _ in stream {}
      try Task.checkCancellation()
      return true
    }

    var snapshot: (started: [URL], finished: [URL], peak: Int, active: Int) {
      (started, finished, peak, active.count)
    }
  }

  @Test(.timeLimit(.minutes(1)))
  func parentCancellationDrainsActiveRetrievalsWithoutStartingQueuedOnes() async {
    let urls = (0 ..< 6).map { URL(string: "https://example.test/document-\($0)")! }
    let (arrivals, continuation) = AsyncStream<URL>.makeStream()
    let gate = CancellationGate(arrivals: continuation)
    let task = Task {
      try await Validator.compile(true, retrieving: urls) { url in
        try await gate.retrieve(url)
      }
    }
    defer {
      task.cancel()
      continuation.finish()
    }
    var iterator = arrivals.makeAsyncIterator()
    for _ in 0 ..< 4 {
      guard await iterator.next() != nil else {
        Issue.record("Retrieval did not start four children")
        return
      }
    }
    task.cancel()
    await #expect(throws: CancellationError.self) {
      _ = try await task.value
    }
    let result = await gate.snapshot
    #expect(Set(result.started) == Set(urls.prefix(4)))
    #expect(Set(result.finished) == Set(result.started))
    #expect(result.peak == 4)
    #expect(result.active == 0)
  }

}
