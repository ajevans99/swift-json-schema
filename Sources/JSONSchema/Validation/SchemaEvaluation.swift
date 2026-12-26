/// A private-to-the-package validation tree used by the builder to select branches
/// without revalidating detached schemas in a different reference or format context.
package struct SchemaEvaluation: Sendable {
  package let schema: JSONValue
  package let instance: JSONValue
  package let result: ValidationResult
  package let children: [SchemaEvaluation]
  package let reference: String?

  package func child(
    schemaTokens: [String],
    instanceTokens: [String] = [],
    instance: JSONValue,
    schema: JSONValue? = nil
  ) -> SchemaEvaluation? {
    let schemaLocation = result.keywordLocation.appending(pointer: .init(tokens: schemaTokens))
    let instanceLocation = result.instanceLocation.appending(pointer: .init(tokens: instanceTokens))
    return children.first {
      $0.reference == nil
        && $0.result.keywordLocation == schemaLocation
        && $0.result.instanceLocation == instanceLocation
        && $0.instance == instance
        && (schema == nil || $0.schema == schema)
    }
  }

  /// Describes a recorded evaluation, whose log refers to the paths and the root of the whole one.
  /// The context keeps the recorded schemas alive.
  fileprivate init(
    _ recorded: Evaluation.RecordedEvaluation,
    context: Context,
    paths: ContiguousArray<EvaluationLog.PathStep>,
    root: InstanceLocations.Location,
    locations: inout InstanceLocations
  ) {
    var log = recorded.log
    log.paths = paths
    log.isComplete = recorded.outcome != .incomplete
    schema = recorded.schema.rawSchema
    instance = recorded.instance
    reference = recorded.reference
    result = ValidationResult(
      EvaluationReport(
        schema: Schema(schema: recorded.schema, context: context),
        instance: root.instance,
        rootLocation: root.pointer,
        instanceLocation: locations[recorded.path].pointer,
        log: log
      ),
      outcome: recorded.outcome
    )
    children = recorded.children.map {
      SchemaEvaluation($0, context: context, paths: paths, root: root, locations: &locations)
    }
  }

  fileprivate init(
    schema: JSONValue,
    instance: JSONValue,
    result: ValidationResult,
    children: [SchemaEvaluation]
  ) {
    self.schema = schema
    self.instance = instance
    self.result = result
    self.children = children
    self.reference = nil
  }
}

extension Schema {
  package func evaluate(_ instance: JSONValue) -> SchemaEvaluation {
    var evaluation = Evaluation(isRecording: true)
    evaluation.startRecording()
    let outcome = evaluate(instance, in: &evaluation)
    let recorded = evaluation.finishRecording()

    let log = evaluation.log(endingWith: outcome)
    let root: InstanceLocations.Location = (JSONPointer(), instance)
    var locations = InstanceLocations(paths: log.paths, root: root)
    return SchemaEvaluation(
      schema: rawSchema,
      instance: instance,
      result: ValidationResult(
        EvaluationReport(
          schema: self,
          instance: instance,
          rootLocation: root.pointer,
          instanceLocation: root.pointer,
          log: log
        ),
        outcome: outcome
      ),
      children: recorded.map {
        SchemaEvaluation(
          $0,
          context: context,
          paths: log.paths,
          root: root,
          locations: &locations
        )
      }
    )
  }
}
