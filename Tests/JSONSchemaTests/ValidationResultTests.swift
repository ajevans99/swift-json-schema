import Dispatch
import Foundation
import Testing

@testable import JSONSchema

/// Results only describe their errors and annotations when those are read.
struct ValidationResultTests {
  private let instances: [JSONValue] = ["text", 1, ["type": 1]]

  private func makeSchema(_ document: String) throws -> Schema {
    try Schema(
      instance: document,
      remoteSchemas: ["https://example.com/remote": ["title": "Remote", "type": "string"]]
    )
  }

  private func describe(_ evaluation: SchemaEvaluation) throws -> [String] {
    try [describe(evaluation.result)] + evaluation.children.flatMap(describe)
  }

  private func describe(_ result: ValidationResult) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try String(decoding: encoder.encode(result), as: UTF8.self)
  }

  @Test(arguments: [
    "false",
    ##"{"title":"Root","type":"string"}"##,
    ##"{"$ref":"#/$defs/text","$defs":{"text":{"title":"Text","type":"string"}}}"##,
    ##"{"$ref":"https://example.com/remote"}"##,
    ##"{"$ref":"https://json-schema.org/draft/2020-12/schema"}"##,
    ##"{"$dynamicRef":"#a","$defs":{"a":{"$dynamicAnchor":"a","title":"A","type":"string"}}}"##,
  ])
  func resultsOutliveTheirSchema(document: String) throws {
    let schema = try makeSchema(document)
    let expectedResults = try instances.map { try describe(schema.validate($0)) }
    let expectedEvaluations = try instances.map { try describe(schema.evaluate($0)) }

    var results: [ValidationResult] = []
    var evaluations: [SchemaEvaluation] = []
    do {
      let shortLived = try makeSchema(document)
      results = instances.map { shortLived.validate($0) }
      evaluations = instances.map(shortLived.evaluate)
    }
    #expect(try results.map(describe) == expectedResults)
    #expect(try evaluations.map(describe) == expectedEvaluations)
  }

  @Test func concurrentReadersSeeTheSameDescription() throws {
    let schema = try makeSchema(
      ##"{"title":"Root","additionalProperties":{"title":"Member","type":"string"}}"##
    )
    let instance: JSONValue = ["a": 1, "b": "text", "c": 2]
    let expected = try describe(schema.validate(instance))

    let result = schema.validate(instance)
    let descriptions = LockIsolated<[String?]>([])
    DispatchQueue.concurrentPerform(iterations: 32) { _ in
      let description = try? describe(result)
      descriptions.withLock { $0.append(description) }
    }
    #expect(descriptions.read { $0 } == Array(repeating: expected, count: 32))
  }

  /// More members and elements than fit in one machine word.
  @Test func unevaluatedLocationsOfLargeInstances() throws {
    let schema = try makeSchema(
      ##"""
      {
        "patternProperties": {"^even": true},
        "unevaluatedProperties": false,
        "contains": {"type": "string"},
        "unevaluatedItems": false
      }
      """##
    )
    let names = (0 ..< 200).map { $0.isMultiple(of: 2) ? "even\($0)" : "odd\($0)" }
    var members = JSONValue.Object()
    for name in names { members[JSONKey(name)] = 1 }
    let object = schema.validate(.object(members))
    #expect(unevaluatedLocations(object) == names.filter { $0.hasPrefix("odd") }.map { "#/\($0)" })
    let matched = object.annotations?.first { $0.keyword == "patternProperties" }?.jsonValue
    #expect(matched == .array(names.filter { $0.hasPrefix("even") }.map(JSONValue.string)))

    let matches = [0, 63, 64, 127, 128, 199]
    let elements = (0 ..< 200).map { matches.contains($0) ? "text" : JSONValue.integer($0) }
    let array = schema.validate(.array(elements))
    #expect(
      unevaluatedLocations(array) == (0 ..< 200).filter { !matches.contains($0) }.map { "#/\($0)" }
    )
    let contained = array.annotations?.first { $0.keyword == "contains" }?.jsonValue
    #expect(contained == .array(matches.map(JSONValue.integer)))
  }

  private func unevaluatedLocations(_ result: ValidationResult) -> [String]? {
    result.errors?.first { $0.keyword.hasPrefix("unevaluated") }?
      .errors?
      .map(\.instanceLocation.description)
  }
}
