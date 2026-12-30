import Testing

@testable import JSONSchema

struct DirectOutputRenderingTests {
  @Test func detailedOnlyCondensesSingleChildBranchesAndPreservesLeafOrder() throws {
    func error(_ name: String, children: [ValidationError]? = nil) -> ValidationError {
      ValidationError(
        keyword: name,
        message: name,
        keywordLocation: .init(tokens: [name]),
        instanceLocation: .init(),
        errors: children
      )
    }
    let branch = error(
      "allOf",
      children: [
        error("wrapper", children: [error("first")]), error("second"),
      ]
    )
    let result = ValidationResult(
      valid: false,
      keywordLocation: .init(),
      instanceLocation: .init(),
      errors: [branch]
    )
    let basic = try #require(result.renderedOutput(level: .basic).object?["errors"]?.array)
    #expect(basic.compactMap { $0.object?["error"]?.string } == ["first", "second"])
    let detailed = try #require(
      result.renderedOutput(level: .detailed).object?["errors"]?.array?.first?.object
    )
    #expect(detailed["keywordLocation"] == "/allOf")
    #expect(
      detailed["errors"]?.array?.compactMap { $0.object?["error"]?.string } == ["first", "second"]
    )
    let verbose = try #require(
      result.renderedOutput(level: .verbose).object?["errors"]?.array?.first?.object
    )
    #expect(verbose["errors"]?.array?.first?.object?["keywordLocation"] == "/wrapper")
    #expect(
      verbose["errors"]?.array?.first?.object?["errors"]?.array?.first?.object?["error"] == "first"
    )
  }
}
