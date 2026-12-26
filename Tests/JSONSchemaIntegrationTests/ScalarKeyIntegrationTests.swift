import CustomDump
import Foundation
import JSONSchema
import JSONSchemaBuilder
import Testing

@Schemable
private struct ScalarMacroNames: Equatable {
  @SchemaOptions(.key("é"))
  let first: Int
  @SchemaOptions(.key("é"))
  let second: String
}

@Schemable
private struct ScalarMacroDictionary {
  let data: [String: Int]
}

@Schemable
private struct ScalarNamedFirst {
  static var schemaDefinitionName: String { "\u{e9}" }
  let value: Int
}

@Schemable
private struct ScalarNamedSecond {
  static var schemaDefinitionName: String { "e\u{301}" }
  let value: String
}

struct ScalarKeyIntegrationTests {
  @Test func explicitPropertiesAndCompiledMacroRetainBothNames() throws {
    let input = try JSONValue.parse(#"{"\u00e9":1,"e\u0301":"two"}"#)
    let component = JSONObject {
      JSONProperty(key: "\u{e9}") { JSONInteger() }.required()
      JSONProperty(key: "e\u{301}") { JSONString() }.required()
    }
    let output = try #require(component.parse(input).value)
    #expect(output.0 == 1)
    #expect(output.1 == "two")
    #expect(component.schemaValue["properties"]?.object?.count == 2)
    #expect(component.definition().validate(input).isValid)
    expectNoDifference(
      ScalarMacroNames.schema.parse(input).value,
      ScalarMacroNames(first: 1, second: "two")
    )
    #expect(ScalarMacroNames.schema.definition().validate(input).isValid)
  }

  @Test func additionalAndPatternOutputsRejectCanonicalCollisions() throws {
    let input = try JSONValue.parse(#"{"\u00e9":1,"e\u0301":2}"#)
    let additional = JSONObject()
      .additionalProperties { JSONInteger() }
      .map { $0.1.matches }
    let additionalIssue = additional.parse(input).errors?.first
    guard case .keyConversionFailed(.canonicalCollision(let first, let second)) = additionalIssue
    else {
      Issue.record("additionalProperties must report a canonical key collision")
      return
    }
    #expect(first == "\u{e9}")
    #expect(second == "e\u{301}")
    #expect(additional.parse(["ordinary": 1, "other": 2]).value == ["ordinary": 1, "other": 2])

    let patterns = JSONObject()
      .patternProperties { JSONProperty(key: ".*") { JSONInteger() }.required() }
    let patternIssue = patterns.parse(input).errors?.first
    guard case .keyConversionFailed(.canonicalCollision(let first, let second)) = patternIssue
    else {
      Issue.record("patternProperties must report a canonical key collision")
      return
    }
    #expect(first == "\u{e9}")
    #expect(second == "e\u{301}")
    #expect(patterns.parse(["ordinary": 1]).value?.1.matches["ordinary"]?.value == 1)

    let validator = JSONObject().additionalProperties { JSONInteger() }.definition()
    #expect(validator.validate(input).isValid)
  }

  @Test func compiledStringDictionaryMacroRejectsCollisions() throws {
    let input = try JSONValue.parse(#"{"data":{"\u00e9":1,"e\u0301":2}}"#)
    let result = ScalarMacroDictionary.schema.parse(input)
    #expect(result.value == nil)
    guard case .keyConversionFailed(.canonicalCollision) = result.errors?.first else {
      Issue.record("Generated String dictionary conversion must reject, not discard, a name")
      return
    }
    #expect(
      ScalarMacroDictionary.schema.parse(["data": ["ordinary": 1]]).value?.data == ["ordinary": 1]
    )
  }

  @Test func documentDefinitionsAndReferencesRetainBothNames() throws {
    let document = try SchemaDocument {
      JSONObject {
        JSONProperty(key: "first") { JSONReusable(ScalarNamedFirst.self) }.required()
        JSONProperty(key: "second") { JSONReusable(ScalarNamedSecond.self) }.required()
      }
    }
    #expect(document.schemaValue["$defs"]?.object?.count == 2)
    let input: JSONValue = ["first": ["value": 1], "second": ["value": "two"]]
    let output = try #require(document.parse(input).value)
    #expect(output.0.value == 1)
    #expect(output.1.value == "two")
    #expect(document.definition().validate(input).isValid)
    #expect(
      !document.definition().validate(["first": ["value": "wrong"], "second": ["value": 2]]).isValid
    )
  }

  @Test func inlinedDefinitionsRetainBothNames() throws {
    let document = try SchemaDocument(references: .reusedTypes) {
      JSONObject {
        JSONProperty(key: "first") { JSONReusable(ScalarNamedFirst.self) }.required()
        JSONProperty(key: "second") { JSONReusable(ScalarNamedSecond.self) }.required()
      }
    }
    #expect(document.schemaValue["$defs"] == nil)
    let input: JSONValue = ["first": ["value": 1], "second": ["value": "two"]]
    #expect(document.definition().validate(input).isValid)
    #expect(
      !document.definition().validate(["first": ["value": "wrong"], "second": ["value": 2]]).isValid
    )
  }

  @Test func nestedCodableCollisionHasPathAndUnderlyingCause() throws {
    let collision = try JSONValue.parse(#"{"\u00e9":1,"e\u0301":2}"#)
    do {
      _ = try JSONEncoder().encode(JSONValue.object(["outer": collision]))
      Issue.record("Expected a strict object-key encoding failure")
    } catch EncodingError.invalidValue(_, let context) {
      expectNoDifference(context.codingPath.map(\.stringValue), ["outer"])
      #expect(context.underlyingError is JSONKeyConversionError)
    }
    #expect(try JSONValue.parse(collision.serialized()) == collision)
  }

  @Test func codableCollisionWithAnASCIIName() throws {
    let kelvin = try JSONValue.parse(#"{"K":1,"\u212a":2}"#)
    #expect(kelvin.object?.count == 2)
    #expect(throws: EncodingError.self) { try JSONEncoder().encode(kelvin) }

    let ascii: JSONValue = ["b": 1, "a": 2]
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    #expect(String(decoding: try encoder.encode(ascii), as: UTF8.self) == #"{"a":2,"b":1}"#)
  }
}
