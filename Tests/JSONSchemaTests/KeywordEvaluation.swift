@testable import JSONSchema

extension EvaluatedKeyword {
  /// Evaluates the keyword alone and throws the issue that it reports, if any. The siblings are
  /// what the keywords before it in the same schema would have found out.
  func validate(
    _ instance: JSONValue,
    beside siblings: SiblingResults = SiblingResults(),
    annotations: inout [any AnyAnnotation]
  ) throws(ValidationIssue) {
    var siblings = siblings
    var evaluation = Evaluation()
    let outcome = evaluate(instance, beside: &siblings, in: &evaluation)
    let report = EvaluationReport(
      schema: BooleanSchema(schemaValue: true, location: .init(), context: context.context)
        .asSchema(),
      instance: instance,
      rootLocation: .init(),
      instanceLocation: .init(),
      log: evaluation.log
    )
    annotations = report.annotations ?? []
    if outcome != .valid, case .issue(let issue)? = evaluation.log.failures.last?.reason {
      throw issue
    }
  }

  func validate(
    _ instance: JSONValue,
    beside siblings: SiblingResults = SiblingResults()
  ) throws(ValidationIssue) {
    var annotations: [any AnyAnnotation] = []
    try validate(instance, beside: siblings, annotations: &annotations)
  }
}

extension SiblingResults {
  init(matchCount: Int? = nil, prefixItemCount: Int = 0) {
    self.init(firstAnnotation: 0, allowsNoMatches: false)
    self.matchCount = matchCount
    self.prefixItemCount = prefixItemCount
  }
}

extension [any AnyAnnotation] {
  func value<K: AnnotationProducingKeyword>(of keyword: K.Type) -> K.AnnotationValue? {
    lazy.compactMap { $0 as? Annotation<K> }.first?.value
  }
}
