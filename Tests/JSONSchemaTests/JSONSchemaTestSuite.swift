import Foundation
import Testing

@testable import JSONSchema

struct JSONSchemaTestSuite {
  static let unsupportedFilePaths: [String] = []

  /// Test cases known to fail today, skipped from the official suite to keep
  /// CI green while the underlying gaps are tracked. Each entry must include
  /// a `reason` linking to the issue or PR that will resolve it. `path` is the
  /// file's path below `tests/`, such as `draft7/ref.json`. Filter applies at
  /// the `(group, case)` granularity — a `nil` `testCase` skips every case in
  /// the group; a non-nil value skips just that one.
  static let unsupportedTests:
    [(path: String, description: String, testCase: String?, reason: String)] = []

  static let flattenedArguments = requiredFixtures { try fixtures(for: "draft2020-12") }
  static let draft7Arguments = requiredFixtures { try fixtures(for: "draft7") }

  private static func fixtures(
    for draft: String
  ) throws -> [(schemaTest: JSONSchemaTest, path: URL)] {
    let loader = try FileLoader<[JSONSchemaTest]>(
      subdirectory: "JSON-Schema-Test-Suite/tests/\(draft)",
      decode: JSONSchemaTest.parseFixtures
    )
    var files = try loader.loadNonEmptyFiles()
    for name in ["bignum", "float-overflow"] {
      let path = loader.directory.appendingPathComponent("optional/\(name).json")
      let groups = try loader.loadFile(at: path)
      guard !groups.isEmpty else {
        throw FixtureLoadingError(path: path, reason: "Fixture contains no test groups")
      }
      files.append((path, groups))
    }
    return
      files
      .filter { unsupportedFilePaths.contains($0.url.lastPathComponent) == false }
      .flatMap { path, schemaTests in
        schemaTests.map { ($0, path) }
      }
  }

  static let remotes = Result { try RemoteLoader().loadSchemas() }

  @Test func fixtureLoadingPreservesNumericTokens() throws {
    let data = Data(
      #"[{"description":"lossless","schema":{"maximum":9007199254740993},"tests":[{"description":"huge","data":1e1000,"valid":false}]}]"#
        .utf8
    )
    let fixture = try #require(JSONSchemaTest.parseFixtures(data).first)
    #expect(fixture.schema.object?["maximum"]?.numberLiteral?.rawValue == "9007199254740993")
    #expect(fixture.tests.first?.data.numberLiteral?.rawValue == "1e1000")
  }

  @Test func fixtureLoadingSupportsValidationSpecifications() throws {
    let data = Data(
      #"[{"description":"maxProperties","specification":[{"validation":"6.5.1"}],"schema":{"maxProperties":2},"tests":[{"description":"valid","data":{},"valid":true}]}]"#
        .utf8
    )
    let fixture = try #require(JSONSchemaTest.parseFixtures(data).first)
    #expect(fixture.specification?.first?.validation == "6.5.1")
  }

  @Test(arguments: flattenedArguments)
  func schemaTest(_ schemaTest: JSONSchemaTest, path: URL) throws {
    try run(schemaTest, path: path, dialect: .draft2020_12)
  }

  @Test(arguments: draft7Arguments)
  func draft7SchemaTest(_ schemaTest: JSONSchemaTest, path: URL) throws {
    try run(schemaTest, path: path, dialect: .draft7)
  }

  private func run(_ schemaTest: JSONSchemaTest, path: URL, dialect: Dialect) throws {
    try #require(
      !schemaTest.tests.isEmpty,
      "No test cases in \(schemaTest.description) at \(path.path)"
    )
    let pathFile = path.pathComponents.drop { $0 != "tests" }.dropFirst().joined(separator: "/")
    let groupSkipped = Self.unsupportedTests.contains { entry in
      entry.path == pathFile
        && entry.description == schemaTest.description
        && entry.testCase == nil
    }
    guard !groupSkipped else { return }

    let schema = try Schema(
      rawSchema: schemaTest.schema,
      context: .init(dialect: dialect, remoteSchema: Self.remotes.get())
    )

    let validator = try Validator.compile(
      schemaTest.schema,
      dialect: dialect,
      remoteSchemas: Self.remotes.get()
    )

    // The pinned official Draft 7 and 2020-12 fixture groups are an
    // admission contract for the frozen diagnostic path. Do not silently
    // turn a regression into a passing legacy-only validation.
    #expect(
      validator.hasLockFreeDiagnostics,
      "Frozen diagnostics did not admit \(schemaTest.description) at \(pathFile)"
    )

    // The production compiler only prepares a local-reference DAG with no
    // external documents. The official fixture API supplies its remote corpus
    // even to local-only tests, so exercise that additional eligible entry
    // point as well. Keep the authoritative remote-backed assertions below.
    let localValidator =
      validator.hasPreparedDecisionPlan
      ? nil : try? Validator.compile(schemaTest.schema, dialect: dialect)

    for testCase in schemaTest.tests {
      let caseSkipped = Self.unsupportedTests.contains { entry in
        entry.path == pathFile
          && entry.description == schemaTest.description
          && entry.testCase == testCase.description
      }
      guard !caseSkipped else { continue }

      let validationResult = schema.validate(testCase.data)
      if validator.hasLockFreeDiagnostics {
        let (valid, preparedResult) = withoutPackageLocks {
          (validator.isValid(testCase.data), validator.validate(testCase.data))
        }
        #expect(valid == validationResult.isValid)
        #expect(preparedResult == validationResult)
        #expect(
          try preparedResult.renderedOutput(level: .verbose)
            == validationResult.renderedOutput(level: .verbose)
        )
      } else if validator.hasPreparedDecisionPlan {
        #expect(validator.isValid(testCase.data) == validationResult.isValid)
        let preparedResult = validator.validate(testCase.data)
        #expect(
          try preparedResult.renderedOutput(level: .verbose)
            == validationResult.renderedOutput(level: .verbose)
        )
      }

      if let localValidator,
        localValidator.hasPreparedDecisionPlan || localValidator.hasBoundReferenceDiagnostics
      {
        #expect(localValidator.hasLockFreeDiagnostics)
        let (valid, preparedResult) = withoutPackageLocks {
          (localValidator.isValid(testCase.data), localValidator.validate(testCase.data))
        }
        #expect(valid == testCase.valid)
        #expect(preparedResult.isValid == testCase.valid)
        #expect(
          try preparedResult.renderedOutput(level: .verbose)
            == validationResult.renderedOutput(level: .verbose)
        )
      }

      let comment: () -> Testing.Comment = {
        """
        Schema Test: "\(schemaTest.description)" @ \(path)
        ```json
        \(try! schemaTest.schema.json())
        ```

        Test Case: "\(testCase.description)"
        ```json
        \(try! testCase.data.json())
        ```

        Valid?:
        - Expected: \(testCase.valid)
        - Recieved: \(validationResult.isValid)

        Full result:
        ```json
        \(try! validationResult.json())
        ```
        """
      }

      #expect(
        testCase.valid == validationResult.isValid,
        comment()
      )
    }
  }

  @Test(arguments: [
    (#"{"$defs":{"foo":{"type":"integer"}}}"#, true),
    (#"{"$defs":{"foo":{"type":1}}}"#, false),
    (#"{"minLength":1}"#, true),
    (#"{"minLength":-1}"#, false),
  ])
  func bundledMetaSchemaReference(instance: String, isValid: Bool) throws {
    let schema = try Schema(
      rawSchema: [
        "$schema": .string(Dialect.draft2020_12.rawValue),
        "$ref": .string(Dialect.draft2020_12.rawValue),
      ],
      context: .init(dialect: .draft2020_12)
    )
    let result = schema.validate(try JSONValue.parse(instance))
    #expect(result.isEvaluationComplete)
    #expect(result.isValid == isValid)
  }
}

struct JSONSchemaTest: Sendable, Codable {
  struct Spec: Sendable, Codable {
    let core: String?
    let validation: String?
    let quote: String?
  }

  struct TestCase: Sendable, Codable {
    let description: String
    let data: JSONValue
    let valid: Bool
  }

  let description: String
  let specification: [Spec]?
  let schema: JSONValue
  let tests: [TestCase]

  /// Keep schema and instance number tokens intact when loading the official suite.
  static func parseFixtures(_ data: Data) throws -> [JSONSchemaTest] {
    func malformed() -> DecodingError {
      .dataCorrupted(.init(codingPath: [], debugDescription: "Invalid JSON Schema test fixture"))
    }
    guard let groups = try JSONValue.parse(data).array else { throw malformed() }
    return try groups.map { group in
      guard let fields = group.object,
        let description = fields["description"]?.string,
        let schema = fields["schema"],
        let cases = fields["tests"]?.array
      else { throw malformed() }
      let specification: [Spec]?
      if let value = fields["specification"] {
        guard let specs = value.array else { throw malformed() }
        specification = try specs.map { spec in
          guard let specFields = spec.object else { throw malformed() }
          let core = specFields["core"]?.string
          let validation = specFields["validation"]?.string
          guard core != nil || validation != nil else { throw malformed() }
          return Spec(
            core: core,
            validation: validation,
            quote: specFields["quote"]?.string
          )
        }
      } else {
        specification = nil
      }
      let tests = try cases.map { test in
        guard let fields = test.object,
          let description = fields["description"]?.string,
          let data = fields["data"],
          let valid = fields["valid"]?.boolean
        else { throw malformed() }
        return TestCase(description: description, data: data, valid: valid)
      }
      return JSONSchemaTest(
        description: description,
        specification: specification,
        schema: schema,
        tests: tests
      )
    }
  }
}

extension JSONSchemaTest: CustomTestStringConvertible {
  public var testDescription: String { description }
}

extension Schema {
  /// Pretty-printed JSON of this schema in deterministic dialect order.
  /// Used for failure diagnostics in the test-suite drivers; goes through
  /// the direct ``Schema/jsonValue`` accessor so output is byte-stable
  /// across runs without a `JSONEncoder` round-trip. Keyword order
  /// matches the dialect's registration order (e.g. `$id` before `type`),
  /// not necessarily the source schema's declared order.
  func json() throws -> String {
    try jsonValue.serialized(options: .pretty)
  }
}

extension JSONValue {
  /// Pretty-printed JSON of this value, preserving declared key order via
  /// ``OrderedJSON/JSONValue/serialized(options:)``.
  func json() throws -> String {
    try serialized(options: .pretty)
  }
}

extension ValidationResult {
  /// Pretty-printed JSON of this validation result in deterministic order.
  /// Uses the direct ``ValidationResult/jsonValue`` accessor; no
  /// `JSONEncoder` roundtrip required.
  func json() throws -> String {
    try jsonValue.serialized(options: .pretty)
  }
}
