import Foundation
import Testing

@testable import JSONSchema

struct ReferenceCachePublicationTests {
  @Test func competingStaticTargetsAgreeOnTheFirstPublishedSchema() async throws {
    let context = Context(dialect: .draft2020_12)
    let url = URL(string: "https://example.com/reference")!
    let accepting = try Schema(rawSchema: true, context: context)
    let rejecting = try Schema(rawSchema: false, context: context)

    let responses = await withTaskGroup(of: Bool.self, returning: [Bool].self) { group in
      for index in 0 ..< 64 {
        group.addTask {
          context.cacheReferenceTarget(index.isMultiple(of: 2) ? accepting : rejecting, for: url)
            .validate(0).isValid
        }
      }
      var results: [Bool] = []
      for await value in group { results.append(value) }
      return results
    }
    #expect(responses.count == 64)
    let first = try #require(responses.first)
    #expect(responses.allSatisfy { $0 == first })
    #expect(context.referenceTarget(for: url)?.validate(0).isValid == first)
  }

  @Test func competingDynamicTargetsReusePublishedSchema() async throws {
    let context = Context(dialect: .draft2020_12)
    let url = URL(string: "https://example.com/dynamic")!
    let key = Context.DynamicTargetKey(document: url, pointer: "#/$defs/anchor", baseURI: url)
    let accepting = try Schema(rawSchema: true, context: context)
    let rejecting = try Schema(rawSchema: false, context: context)

    let responses = await withTaskGroup(of: Bool.self, returning: [Bool].self) { group in
      for index in 0 ..< 64 {
        group.addTask {
          context.cacheDynamicTarget(index.isMultiple(of: 2) ? accepting : rejecting, for: key)
            .validate(0).isValid
        }
      }
      var results: [Bool] = []
      for await value in group { results.append(value) }
      return results
    }
    #expect(responses.count == 64)
    let first = try #require(responses.first)
    #expect(responses.allSatisfy { $0 == first })
    #expect(context.dynamicTarget(for: key)?.validate(0).isValid == first)
  }
}
