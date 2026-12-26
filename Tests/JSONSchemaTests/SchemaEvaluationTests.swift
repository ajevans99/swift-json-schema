import Testing

@testable import JSONSchema

/// Subschemas that are looked up have to look as if the whole evaluation had been recorded.
struct SchemaEvaluationTests {
  private let schema = """
    {
      "$dynamicAnchor": "node",
      "properties": {
        "name": {"title": "Name", "type": "string"},
        "kids": {"items": {"$dynamicRef": "#node"}},
        "pair": {"prefixItems": [{"type": "integer"}], "items": {"type": "string"}},
        "kind": {"oneOf": [{"$ref": "#/$defs/text"}, {"type": "integer", "multipleOf": 2}, 1]}
      },
      "patternProperties": {"^x-": {"type": "null"}},
      "additionalProperties": {"not": {"type": "string"}},
      "propertyNames": {"maxLength": 5},
      "$defs": {"text": {"minLength": 2, "type": "string"}}
    }
    """

  private func keyword(_ name: String?) throws -> any Keyword.Type {
    let table = Dialect.draft2020_12.keywordTable
    return table.types[try #require(table.order(of: JSONKey(name ?? "")))]
  }

  @Test(arguments: [
    #"{"name": "a", "kids": [{"name": 1}, {"kids": [{}]}], "kind": 4}"#,
    #"{"name": 1, "pair": [1, "a", 2], "kind": "ab", "x-a": 1, "other": "text"}"#,
    #"{"kind": "a", "other-name": [], "kids": 1}"#,
  ])
  func childrenMatchTheRecording(instance: String) throws {
    let evaluation = try Schema(instance: schema).evaluate(JSONValue.parse(instance))
    var count = 0
    func check(_ evaluation: SchemaEvaluation) throws {
      let location = evaluation.result.keywordLocation.path
      let instanceLocation = evaluation.result.instanceLocation.path
      for recorded in evaluation.children {
        count += 1
        let found: SchemaEvaluation?
        if let reference = recorded.reference {
          found = evaluation.target(of: try keyword(reference), instance: recorded.instance)
        } else {
          let step = recorded.result.keywordLocation.path.dropFirst(location.count)
          found = evaluation.child(
            of: try keyword(step.first?.key.rawValue),
            at: step.dropFirst().first,
            appliedTo: recorded.result.instanceLocation.path.dropFirst(instanceLocation.count)
              .first,
            instance: recorded.instance
          )
        }
        #expect(found?.result == recorded.result)
        #expect(found?.result.jsonValue == recorded.result.jsonValue)
        #expect(found?.schema == recorded.schema)
        #expect(found?.reference == recorded.reference)
        if let found { try check(found) }
      }
    }
    try check(evaluation)
    #expect(count > 0)
  }

  @Test func onlyFindsWhatWasEvaluated() throws {
    let evaluation = try Schema(instance: schema).evaluate(["name": "a", "x-a": .null])
    func child(
      _ keyword: any Keyword.Type,
      _ name: String,
      _ part: String,
      _ instance: JSONValue
    ) -> Bool {
      evaluation.child(of: keyword, at: .key(name), appliedTo: .key(part), instance: instance)
        != nil
    }
    #expect(child(Keywords.Properties.self, "name", "name", "a"))
    #expect(!child(Keywords.Properties.self, "name", "name", "b"))
    #expect(!child(Keywords.Properties.self, "name", "kind", "a"))
    #expect(!child(Keywords.Properties.self, "kind", "kind", 4))
    #expect(!child(Keywords.Properties.self, "unknown", "unknown", "a"))
    #expect(!child(Keywords.DependentSchemas.self, "name", "name", "a"))
    #expect(child(Keywords.PatternProperties.self, "^x-", "x-a", .null))
    #expect(!child(Keywords.PatternProperties.self, "^x-", "name", "a"))
    #expect(evaluation.target(of: Keywords.Reference.self, instance: evaluation.instance) == nil)
  }
}
