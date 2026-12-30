import Foundation
import Testing

@testable import JSONSchema

struct FrozenConfigurationTests {
  @Test(arguments: [Dialect.draft2020_12, .draft7])
  func preparedConfigurationIsFrozenAcrossResourceViews(dialect: Dialect) {
    let context = Context(
      dialect: dialect,
      remoteSchema: ["https://example.com/remote": ["type": "string"]],
      formatValidators: [],
      preparesDecisionPlan: dialect == .draft2020_12,
      collectsResourceIdentities: true
    )
    let borrowed = context.borrowing()
    #expect(context.hasFrozenConfiguration)
    #expect(borrowed.hasFrozenConfiguration)
    #expect(borrowed.retaining().hasFrozenConfiguration)
    #expect(context.independentDocumentScope().hasFrozenConfiguration)
    #expect(borrowed.scoped(to: .draft7).hasFrozenConfiguration)
    #expect(context.remoteSchemaStorage["https://example.com/remote"] == ["type": "string"])
  }

  @Test func legacyContextStillAllowsUpdatingSuppliedDocuments() {
    let context = Context(dialect: .draft2020_12)
    #expect(!context.hasFrozenConfiguration)
    context.remoteSchemaStorage["https://example.com/remote"] = ["type": "integer"]
    #expect(context.remoteSchemaStorage["https://example.com/remote"] == ["type": "integer"])
    #expect(!context.borrowing().hasFrozenConfiguration)
  }
}
