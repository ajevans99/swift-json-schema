import Foundation
import OrderedCollections
import Testing

@testable import JSONSchema

struct AnnotationContainerTests {
  @Test func absoluteSourceIdentityTakesPrecedenceOverRelativePointers() throws {
    let absolute = try #require(URL(string: "https://example.com/embedded#/allOf/0/default"))
    let locations: [JSONPointer] = ["/$defs/embedded/allOf/0/default", "/allOf/0/default"]
    let keywords = locations.map { _ in Keywords.Default(value: [1]) }
    var index = AnnotationIndex(paths: [])
    for (position, keyword) in keywords.enumerated() {
      let source = index.source(of: keyword, at: .init(pointer: locations[position], url: absolute))
      let first = index.firstPosition(
        from: source,
        about: EvaluationLog.root,
        orElse: position
      )
      #expect(first == 0)
    }
  }

  @Test func embeddedResourceReferencesShareAnAbsoluteSource() throws {
    let schema = try Schema(
      instance: """
        {
          "$id": "https://example.com/root",
          "$defs": {
            "embedded": {"$id": "embedded", "allOf": [{"default": [1]}]}
          },
          "allOf": [
            {"$ref": "embedded"},
            {"$ref": "embedded#/allOf/0"}
          ]
        }
        """
    )
    let result = schema.validate(.null)
    #expect(result.isValid)
    let defaults = (result.annotations ?? []).filter { $0.keyword == "default" }
    #expect(defaults.count == 1)
    #expect(defaults.first?.jsonValue == [1])
    #expect(
      defaults.first?.absoluteSchemaLocation?.absoluteString
        == "https://example.com/embedded#/allOf/0/default"
    )
  }

  @Test(arguments: [
    "#/$defs/embedded/properties/x",
    "https://example.com/nested/embedded#/properties/x",
  ])
  func descendantReferencesInheritEmbeddedResourceURI(reference: String) throws {
    let schema = try Schema(
      rawSchema: [
        "$id": "https://example.com/root",
        "$defs": [
          "embedded": [
            "$id": "nested/embedded",
            "properties": [
              "x": ["title": "X", "$ref": "sibling"]
            ],
          ]
        ],
        "$ref": .string(reference),
      ],
      context: .init(
        dialect: .draft2020_12,
        remoteSchema: [
          "https://example.com/nested/sibling": ["type": "integer"]
        ]
      )
    )
    let result = schema.validate(1)
    #expect(result.isValid)
    #expect(result.isEvaluationComplete)
    let title = try #require(result.annotations?.first { $0.keyword == "title" })
    #expect(title.schemaLocation.jsonPointerString == "/$defs/embedded/properties/x/title")
    #expect(
      title.absoluteSchemaLocation?.absoluteString
        == "https://example.com/nested/embedded#/properties/x/title"
    )
    #expect(!schema.validate("not an integer").isValid)
  }

  @Test func descendantReferenceCrossesMultipleRelativeResourceIDs() throws {
    let schema = try Schema(
      instance: """
        {
          "$id": "https://example.com/root",
          "$defs": {
            "outer": {
              "$id": "outer/",
              "$defs": {
                "inner": {
                  "$id": "inner/",
                  "properties": {"x": {"title": "X"}}
                }
              }
            }
          },
          "$ref": "#/$defs/outer/$defs/inner/properties/x"
        }
        """
    )
    let result = schema.validate(.null)
    #expect(result.isValid)
    let title = try #require(result.annotations?.first { $0.keyword == "title" })
    #expect(
      title.absoluteSchemaLocation?.absoluteString
        == "https://example.com/outer/inner/#/properties/x/title"
    )
  }

  @Test func inactiveVocabularyKeywordsAreLiteralAnnotations() throws {
    let schema = try Schema(
      instance: """
        {
          "$schema": "https://example.com/core-only",
          "type": "integer",
          "minimum": 9.2700,
          "properties": {"x": {"$ref": "urn:missing"}}
        }
        """,
      remoteSchemas: [
        "https://example.com/core-only": [
          "$vocabulary": ["https://json-schema.org/draft/2020-12/vocab/core": true]
        ]
      ]
    )
    let result = schema.validate(["x": "not an integer"])
    #expect(result.isValid)
    #expect(result.isEvaluationComplete)
    let annotations = try #require(result.annotations)
    #expect(annotations.map(\.keyword) == ["minimum", "properties", "type"])
    #expect(try annotations.first?.jsonValue.serialized() == "9.2700")
    #expect(annotations.last?.jsonValue == "integer")
    #expect(annotations[1].jsonValue == ["x": ["$ref": "urn:missing"]])
  }

  /// The vocabulary doesn't have the keyword, but the target of a reference doesn't know about it.
  @Test func unknownKeywordsAreNotTheSameAsKnownOnes() throws {
    let schema = try Schema(
      instance: """
        {
          "$schema": "https://example.com/applicators-only",
          "allOf": [{"title": "A"}, {"$ref": "#/allOf/0"}]
        }
        """,
      remoteSchemas: [
        "https://example.com/applicators-only": [
          "$vocabulary": [
            "https://json-schema.org/draft/2020-12/vocab/core": true,
            "https://json-schema.org/draft/2020-12/vocab/applicator": true,
          ]
        ]
      ]
    )
    let titles = try #require(schema.validate(.null).annotations).filter { $0.keyword == "title" }
    #expect(titles.map(\.jsonValue) == ["A", "A"])
  }

  @Test func repeatedSourcesAreFoundByKeywordAndInstanceLocation() throws {
    let absolute = try #require(URL(string: "https://example.com/schema#/allOf/0/properties"))
    let first = Keywords.Properties(value: [:])
    let second = Keywords.Properties(value: [:])
    let third = Keywords.Properties(value: [:])
    let firstAgain = Keywords.Properties(value: [:])
    // Both paths lead to the same child of the instance.
    let child: Int32 = 0
    let childAgain: Int32 = 1
    var index = AnnotationIndex(
      paths: [.init(parent: -1, position: 3), .init(parent: -1, position: 3)]
    )
    var count = 0
    func firstPosition(
      of keyword: Keywords.Properties,
      at pointer: JSONPointer,
      url: URL? = nil,
      about path: Int32 = EvaluationLog.root
    ) -> Int {
      defer { count += 1 }
      let source = index.source(of: keyword, at: .init(pointer: pointer, url: url))
      return index.firstPosition(from: source, about: path, orElse: count)
    }

    #expect(firstPosition(of: first, at: "/allOf/0/properties", url: absolute) == 0)
    #expect(firstPosition(of: second, at: "/properties/child/properties", about: child) == 1)
    // The same keyword, compiled another time, and different ones that must stay separate.
    #expect(firstPosition(of: firstAgain, at: "/$ref/properties", url: absolute) == 0)
    #expect(firstPosition(of: third, at: "/allOf/1/properties") == 3)
    #expect(firstPosition(of: second, at: "/properties/child/properties") == 4)
    #expect(firstPosition(of: second, at: "/properties/child/properties", about: childAgain) == 1)
  }

  /// Both references lead to the same schema, but it knows other properties in each of them.
  @Test func repeatedAnnotationsWithOtherValuesAreMerged() throws {
    func schema(knowing name: String) -> JSONValue {
      [
        "$id": .string("knows-\(name)"),
        "$ref": "base",
        "$defs": ["known": ["$dynamicAnchor": "known", "properties": [name: true]]],
      ]
    }
    let schema = try Schema(
      rawSchema: [
        "$id": "https://example.com/root",
        "allOf": [["$ref": "knows-a"], ["$ref": "knows-b"]],
        "$defs": [
          "a": schema(knowing: "a"),
          "b": schema(knowing: "b"),
          "base": [
            "$id": "base",
            "$dynamicRef": "#known",
            "unevaluatedProperties": true,
            "$defs": ["known": ["$dynamicAnchor": "known"]],
          ],
        ],
      ],
      context: Context(dialect: .draft2020_12)
    )
    let result = schema.validate(["a": 1, "b": 2, "c": 3])
    let annotations = try #require(result.annotations)
    let unevaluated = annotations.filter { $0.keyword == "unevaluatedProperties" }
    #expect(unevaluated.map(\.jsonValue) == [["b", "c", "a"]])
    #expect(annotations.map(\.keyword) == ["properties", "unevaluatedProperties", "properties"])

    let output = try result.renderedOutput(level: .basic).object?["annotations"]?.array
    #expect(output?.map { $0.object?["annotation"] } == annotations.map(\.jsonValue))
  }

  /// All references lead to the same `contains`, but the last two match another element.
  @Test(
    arguments: [
      [["$ref": "first"], ["allOf": [["$ref": "second"], ["$ref": "second"]]]],
      [["$ref": "first"], ["$ref": "second"], ["$ref": "second"]],
    ] as [JSONValue]
  )
  func mergedMatchesAreListedOnce(references: JSONValue) throws {
    func schema(matching value: JSONValue) -> JSONValue {
      ["$ref": "list", "$defs": ["item": ["$dynamicAnchor": "item", "const": value]]]
    }
    let schema = try Schema(
      rawSchema: [
        "$id": "https://example.com/root",
        "allOf": references,
        "$defs": [
          "first": ["$id": "first", "allOf": [schema(matching: 1)]],
          "second": ["$id": "second", "allOf": [schema(matching: 2)]],
          "list": [
            "$id": "list",
            "contains": ["$dynamicRef": "#item"],
            "$defs": ["item": ["$dynamicAnchor": "item"]],
          ],
        ],
      ],
      context: Context(dialect: .draft2020_12)
    )
    let annotations = try #require(schema.validate([1, 2, 3]).annotations)
    #expect(annotations.map(\.jsonValue) == [[0, 1]])
  }

  @Test(arguments: ["allOf", "anyOf"])
  func preservesSourcesAndAggregatesEvaluatedProperties(applicator: String) throws {
    let schema = try Schema(
      instance: """
        {
          "\(applicator)": [
            {"properties": {"x": {"title": "X"}}},
            {"$ref": "#/$defs/y"}
          ],
          "$defs": {"y": {"properties": {"y": {"title": "Y"}}}},
          "unevaluatedProperties": false
        }
        """
    )
    let result = schema.validate(["x": 1, "y": 2])
    #expect(result.isValid)
    let properties = (result.annotations ?? []).filter { $0.keyword == "properties" }
    #expect(properties.map(\.jsonValue) == [["x"], ["y"]])
    #expect(
      properties.map(\.schemaLocation.jsonPointerString) == [
        "/\(applicator)/0/properties", "/$defs/y/properties",
      ]
    )
  }

  @Test func absoluteLocationsRespectResourceBoundaries() throws {
    let schema = try Schema(
      instance: """
        {
          "$id": "https://example.com/root",
          "title": "Root",
          "properties": {
            "local": {"title": "Local"},
            "embedded": {
              "$id": "embedded",
              "title": "Embedded",
              "properties": {"child": {"title": "Child"}}
            },
            "referenced": {"$ref": "embedded"},
            "remote": {"$ref": "https://example.com/remote"},
            "aliased": {"$ref": "https://example.com/retrieval"}
          }
        }
        """,
      remoteSchemas: [
        "https://example.com/remote": [
          "title": "Remote",
          "properties": ["child": ["title": "Remote child"]],
        ],
        "https://example.com/retrieval": [
          "$id": "https://example.com/canonical",
          "title": "Canonical",
        ],
      ]
    )
    let result = schema.validate([
      "local": 1,
      "embedded": ["child": 1],
      "referenced": ["child": 2],
      "remote": ["child": 3],
      "aliased": 4,
    ])
    #expect(result.isValid)
    let titles = (result.annotations ?? []).filter { $0.keyword == "title" }
    #expect(
      titles.map(\.absoluteSchemaLocation?.absoluteString) == [
        "https://example.com/root#/title",
        "https://example.com/root#/properties/local/title",
        "https://example.com/embedded#/title",
        "https://example.com/embedded#/properties/child/title",
        "https://example.com/embedded#/title",
        "https://example.com/embedded#/properties/child/title",
        "https://example.com/remote#/title",
        "https://example.com/remote#/properties/child/title",
        "https://example.com/canonical#/title",
      ]
    )
  }

  @Test func differentRemoteSourcesWithTheSamePointerRemainDistinct() throws {
    let schema = try Schema(
      instance: """
        {"allOf": [
          {"$ref": "https://example.com/one"},
          {"$ref": "https://example.com/two"}
        ]}
        """,
      remoteSchemas: [
        "https://example.com/one": ["default": [1, 2]],
        "https://example.com/two": ["default": [3, 4]],
      ]
    )
    let result = schema.validate(.null)
    let defaults = (result.annotations ?? []).filter { $0.keyword == "default" }
    #expect(defaults.map(\.jsonValue) == [[1, 2], [3, 4]])
    #expect(
      defaults.map(\.absoluteSchemaLocation?.absoluteString) == [
        "https://example.com/one#/default", "https://example.com/two#/default",
      ]
    )
  }

  @Test func repeatedReferenceDoesNotDuplicateAnArrayValuedAnnotation() throws {
    let schema = try Schema(
      instance: """
        {
          "allOf": [{"$ref": "#/$defs/shared"}, {"$ref": "#/$defs/shared"}],
          "$defs": {"shared": {"default": [1e1000, 9.2700]}}
        }
        """
    )
    let defaults = (schema.validate(.null).annotations ?? []).filter { $0.keyword == "default" }
    #expect(defaults.count == 1)
    #expect(try defaults.first?.jsonValue.serialized() == "[1e1000,9.2700]")
  }

  @Test(arguments: ["allOf", "anyOf"])
  func preservesSourcesAndAggregatesEvaluatedItems(applicator: String) throws {
    let schema = try Schema(
      instance: """
        {
          "\(applicator)": [
            {"contains": {"const": 1}},
            {"contains": {"const": 2}}
          ],
          "unevaluatedItems": false
        }
        """
    )
    let result = schema.validate([1, 2])
    #expect(result.isValid)
    let contains = (result.annotations ?? []).filter { $0.keyword == "contains" }
    #expect(contains.map(\.jsonValue) == [[0], [1]])
    #expect(
      contains.map(\.schemaLocation.jsonPointerString) == [
        "/\(applicator)/0/contains", "/\(applicator)/1/contains",
      ]
    )
  }

  @Test func unknownKeywordsRemainSeparateLiteralAnnotations() throws {
    let schema = try Schema(
      instance: """
        {
          "type": "string",
          "x-first": null,
          "x-second": {"$ref": "urn:missing", "default": 1e1000}
        }
        """
    )
    let result = schema.validate("value")
    #expect(result.isValid)
    let annotations = try #require(result.annotations)
    #expect(annotations.map(\.keyword) == ["x-first", "x-second"])
    #expect(annotations.first?.jsonValue == .null)
    #expect(
      try annotations.last?.jsonValue.serialized()
        == #"{"$ref":"urn:missing","default":1e1000}"#
    )
  }

  @Test func manyUnknownKeywordsKeepTheirOwnLocationsAndValidateInLinearTime() throws {
    func warmValidationTime(keywords count: Int) throws -> Duration {
      let fields = (0 ..< count).map { #""x-ext-\#($0)": \#($0)"# }.joined(separator: ",")
      let schema = try Schema(instance: #"{"type":"object",\#(fields)}"#)
      let result = schema.validate(["a": 1])
      let annotations = try #require(result.annotations)
      #expect(annotations.count == count)
      #expect(
        annotations.map(\.absoluteSchemaLocation?.fragment)
          == (0 ..< count).map { "/x-ext-\($0)" }.sorted()
      )
      let clock = ContinuousClock()
      return (0 ..< 3).map { _ in clock.measure { _ = schema.validate(["a": 1]) } }.min()!
    }

    let small = try warmValidationTime(keywords: 1000)
    let large = try warmValidationTime(keywords: 8000)
    // 8x the keywords costs about 8x as long when linear and about 64x when quadratic.
    #expect(large < small * 24)
  }

  @Test func mergedAnnotationRetainsAvailableAbsoluteLocation() throws {
    let relative = Annotation<Keywords.Properties>(
      keyword: "properties",
      instanceLocation: .init(),
      schemaLocation: "/properties",
      value: ["x"]
    )
    let absolute = Annotation<Keywords.Properties>(
      keyword: "properties",
      instanceLocation: .init(),
      schemaLocation: "/properties",
      absoluteSchemaLocation: URL(string: "https://example.com/schema#/properties"),
      value: ["y"]
    )
    let merged = try #require(relative.merged(with: absolute))
    #expect(merged.absoluteSchemaLocation == absolute.absoluteSchemaLocation)
    #expect(merged.jsonValue == ["x", "y"])
  }
}
