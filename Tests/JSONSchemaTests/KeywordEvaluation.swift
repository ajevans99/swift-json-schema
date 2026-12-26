@testable import JSONSchema

extension Keyword {
  /// Evaluates the keyword alone and throws the issue that it reports, if any. The siblings are
  /// what the keywords before it in the same schema would have found out.
  func validate(
    _ instance: JSONValue,
    beside siblings: SiblingResults = SiblingResults(),
    annotations: inout [any AnyAnnotation]
  ) throws(ValidationIssue) {
    var siblings = siblings
    var evaluation = Evaluation(isRecording: true)
    let outcome = evaluate(instance, beside: &siblings, in: &evaluation)
    let schema = Schema(accepting: true)
    let report = EvaluationReport(
      root: schema,
      schema: schema.schema,
      instance: instance,
      rootLocation: .init(),
      instanceLocation: .init(),
      log: evaluation.log
    )
    annotations = report.annotations ?? []
    guard outcome != .valid, let failure = evaluation.log.failures.last else { return }
    switch failure.reason {
    case .described(let detail): throw failure.source.issue(with: instance, detail: Int(detail))
    case .issue(let issue): throw issue
    case .incomplete, .referenceLoop: throw .evaluationFailed(errors: [])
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
    self.init(allowsNoMatches: false, countsMatches: true)
    self.matchCount = matchCount
    self.prefixItemCount = prefixItemCount
  }
}

extension [any AnyAnnotation] {
  func value<K: AnnotationProducingKeyword>(of keyword: K.Type) -> K.AnnotationValue? {
    lazy.compactMap { $0 as? Annotation<K> }.first?.value
  }
}
