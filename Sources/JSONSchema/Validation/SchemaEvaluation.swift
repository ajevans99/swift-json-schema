import Foundation

/// A schema applied to an instance, or to a part of it.
///
/// Builders use this to select branches without validating detached schemas, which would lack the
/// references and formats of the document around them.
package struct SchemaEvaluation: Sendable {
  fileprivate enum Source: Sendable {
    /// Subschemas are looked up and evaluated when someone asks for them.
    case application(SchemaApplication)
    /// Everything that the evaluation did.
    case recording(SchemaRecording)
  }

  fileprivate let source: Source

  package var schema: JSONValue {
    switch source {
    case .application(let application): application.schema.rawSchema
    case .recording(let recording): recording.schema
    }
  }

  /// The context of the document that the schema was compiled in.
  package var context: Context {
    switch source {
    case .application(let application): application.context
    case .recording(let recording): recording.context
    }
  }

  package var instance: JSONValue {
    switch source {
    case .application(let application): application.instance
    case .recording(let recording): recording.instance
    }
  }

  package var result: ValidationResult {
    switch source {
    case .application(let application): application.result(with: application.outcome)
    case .recording(let recording): recording.result
    }
  }

  /// The result if it isn't valid, which takes less time than getting the result first.
  package var failure: ValidationResult? {
    switch source {
    case .application(let application):
      let outcome = application.outcome
      return outcome == .valid ? nil : application.result(with: outcome)
    case .recording(let recording):
      return recording.result.isValid ? nil : recording.result
    }
  }

  /// The keyword that applied the schema, if it was a reference.
  package var reference: String? {
    switch source {
    case .application(let application): application.reference
    case .recording(let recording): recording.reference
    }
  }

  /// The evaluations of all subschemas that the schema applied.
  package var children: [SchemaEvaluation] {
    switch source {
    case .application(let application): application.recordedChildren
    case .recording(let recording): recording.children
    }
  }

  /// Whether the schema comes from the same document as another one.
  package func isInSameDocument(as other: SchemaEvaluation) -> Bool {
    guard case .application(let application) = source,
      case .application(let otherApplication) = other.source
    else { return false }
    return application.schema.base === otherApplication.schema.base
  }

  /// The evaluation of a schema in the value of a keyword. It has to apply to `instance`, which is
  /// either the same one or its `part`.
  package func child(
    of keyword: String,
    at member: JSONPointer.Component? = nil,
    appliedTo part: JSONPointer.Component? = nil,
    instance: JSONValue,
    schema: JSONValue? = nil
  ) -> SchemaEvaluation? {
    if case .application(let application) = source {
      switch application.schema.application(
        of: keyword,
        at: member,
        to: part,
        of: application.instance
      ) {
      case .schema(let subschema, let expected):
        guard expected == instance,
          schema.map({ $0 == subschema._withUnsafeGuaranteedRef { $0.rawSchema } }) ?? true
        else { return nil }
        return SchemaEvaluation(
          source: .application(application.applying(subschema, to: instance, at: part))
        )
      case .none: return nil
      case .unknown: break
      }
    }

    let schemaLocation = result.keywordLocation.appending(
      pointer: JSONPointer(path: [.key(keyword)] + (member.map { [$0] } ?? []))
    )
    let instanceLocation = result.instanceLocation.appending(
      pointer: JSONPointer(path: part.map { [$0] } ?? [])
    )
    return children.first {
      $0.reference == nil
        && $0.result.keywordLocation == schemaLocation
        && $0.result.instanceLocation == instanceLocation
        && $0.instance == instance
        && (schema == nil || $0.schema == schema)
    }
  }

  /// The evaluation of the schema that a reference leads to.
  package func target(of keyword: String, instance: JSONValue) -> SchemaEvaluation? {
    guard case .application(let application) = source else {
      return children.first { $0.reference == keyword && $0.instance == instance }
    }
    guard application.instance == instance, let target = application.target(of: keyword) else {
      return nil
    }
    return SchemaEvaluation(
      source: .application(
        application.applying(.passUnretained(target), to: instance, reference: keyword)
      )
    )
  }
}

/// A subschema that was found without evaluating anything.
enum SubschemaApplication {
  /// The schema that contains it keeps it alive.
  case schema(Unmanaged<CompiledSchema>, instance: JSONValue)
  /// The keyword doesn't apply a subschema there.
  case none
  /// That depends on more than the keyword.
  case unknown
}

/// A schema on the way from the root of a document, and the part of an instance that it applies to.
///
/// The application of the root schema keeps all schemas alive, and every other one keeps the ones
/// around it alive. None of them retains its schema, because threads that parse values with the
/// same schema would compete for the reference counts.
private final class SchemaApplication: Sendable {
  private let ownSchema: Schema?
  private let rootApplication: Unmanaged<SchemaApplication>?
  private let compiledSchema: Unmanaged<CompiledSchema>
  let instance: JSONValue
  /// How the schema around it applied it.
  let reference: String?
  private let parent: SchemaApplication?
  private let part: JSONPointer.Component?
  private let knownOutcome: Evaluation.Outcome?
  /// The schemas that evaluations are in when they get to this one, outermost first. Dynamic
  /// references depend on the resources of these schemas, so there is only one from each, and none
  /// if there are no dynamic anchors.
  private let enclosingSchemas: [CompiledSchema]
  private let hasDynamicAnchors: Bool

  /// Creates the application of a whole schema. The outcome must be known, so that there is one for
  /// all subschemas too.
  init(root: Schema, instance: JSONValue, outcome: Evaluation.Outcome) {
    precondition(outcome != .incomplete)
    self.ownSchema = root
    self.rootApplication = nil
    self.compiledSchema = Unmanaged.passUnretained(root.schema)
    self.instance = instance
    self.reference = nil
    self.parent = nil
    self.part = nil
    self.knownOutcome = outcome
    self.enclosingSchemas = []
    self.hasDynamicAnchors = root.context.dynamicAnchorVersion > 0
  }

  private init(
    _ schema: Unmanaged<CompiledSchema>,
    to instance: JSONValue,
    at part: JSONPointer.Component?,
    reference: String?,
    in parent: SchemaApplication
  ) {
    self.ownSchema = nil
    self.rootApplication = parent.rootApplication ?? Unmanaged.passUnretained(parent)
    self.compiledSchema = schema
    self.instance = instance
    self.reference = reference
    self.parent = parent
    self.part = part
    self.knownOutcome = nil
    self.hasDynamicAnchors = parent.hasDynamicAnchors
    self.enclosingSchemas =
      parent.hasDynamicAnchors
        && !parent.enclosingSchemas.contains(where: { $0.resource === parent.schema.resource })
      ? parent.enclosingSchemas + [parent.schema] : parent.enclosingSchemas
  }

  /// The schema of the whole document.
  private var root: Schema {
    (ownSchema ?? rootApplication?._withUnsafeGuaranteedRef { $0.ownSchema }).unsafelyUnwrapped
  }

  var schema: CompiledSchema { compiledSchema.takeUnretainedValue() }

  var context: Context { root.context }

  func applying(
    _ subschema: Unmanaged<CompiledSchema>,
    to instance: JSONValue,
    at part: JSONPointer.Component? = nil,
    reference: String? = nil
  ) -> SchemaApplication {
    SchemaApplication(subschema, to: instance, at: part, reference: reference, in: self)
  }

  private var instanceLocation: JSONPointer {
    var path: [JSONPointer.Component] = []
    var application = self
    while let parent = application.parent {
      if let part = application.part { path.append(part) }
      application = parent
    }
    path.reverse()
    return JSONPointer(path: path)
  }

  var outcome: Evaluation.Outcome {
    knownOutcome ?? root.decide(instance, with: schema, inside: enclosingSchemas)
  }

  func result(with outcome: Evaluation.Outcome) -> ValidationResult {
    let location = instanceLocation
    return ValidationResult(
      EvaluationReport(
        root: root,
        schema: schema,
        enclosingSchemas: enclosingSchemas,
        instance: instance,
        rootLocation: location,
        instanceLocation: location,
        log: nil
      ),
      outcome: outcome,
      isComplete: true
    )
  }

  func target(of keyword: String) -> CompiledSchema? {
    schema.connectedTarget(of: keyword, from: root.schema.resource)
      ?? root.target(of: keyword, in: schema, inside: enclosingSchemas)
  }

  var recordedChildren: [SchemaEvaluation] {
    root.recordedEvaluation(
      of: instance,
      at: instanceLocation,
      with: schema,
      inside: enclosingSchemas
    )
    .children
  }
}

/// What an evaluation did.
private final class SchemaRecording: Sendable {
  let schema: JSONValue
  let instance: JSONValue
  let reference: String?
  let context: Context
  let result: ValidationResult
  let children: [SchemaEvaluation]

  init(
    schema: JSONValue,
    instance: JSONValue,
    reference: String? = nil,
    context: Context,
    result: ValidationResult,
    children: [SchemaEvaluation]
  ) {
    self.schema = schema
    self.instance = instance
    self.reference = reference
    self.context = context
    self.result = result
    self.children = children
  }

  /// Describes a recorded evaluation, whose log refers to the paths and the root of the whole one.
  convenience init(
    _ recorded: Evaluation.RecordedEvaluation,
    in root: Schema,
    paths: ContiguousArray<EvaluationLog.PathStep>,
    instance: InstanceLocations.Location,
    locations: inout InstanceLocations
  ) {
    var log = recorded.log
    log.paths = paths
    log.isComplete = recorded.outcome != .incomplete
    self.init(
      schema: recorded.schema.rawSchema,
      instance: recorded.instance,
      reference: recorded.reference,
      context: root.context,
      result: ValidationResult(
        EvaluationReport(
          root: root,
          schema: recorded.schema,
          instance: instance.instance,
          rootLocation: instance.pointer,
          instanceLocation: locations[recorded.path].pointer,
          log: log
        ),
        outcome: recorded.outcome
      ),
      children: recorded.children.map {
        SchemaEvaluation(
          source: .recording(
            SchemaRecording(
              $0,
              in: root,
              paths: paths,
              instance: instance,
              locations: &locations
            )
          )
        )
      }
    )
  }
}

extension Schema {
  package func evaluate(_ instance: JSONValue) -> SchemaEvaluation {
    // Finding subschemas again only leads to the same results if evaluations always do, and if
    // nothing kept this one from getting to them.
    if isRepeatable {
      let outcome = decide(instance, with: schema)
      if outcome != .incomplete {
        return SchemaEvaluation(
          source: .application(
            SchemaApplication(root: self, instance: instance, outcome: outcome)
          )
        )
      }
    }
    return SchemaEvaluation(
      source: .recording(recordedEvaluation(of: instance, at: JSONPointer(), with: schema))
    )
  }

  /// Evaluates a part of an instance and all subschemas that apply to it.
  fileprivate func recordedEvaluation(
    of instance: JSONValue,
    at location: JSONPointer,
    with schema: CompiledSchema,
    inside enclosingSchemas: [CompiledSchema] = []
  ) -> SchemaRecording {
    var evaluation = Evaluation(isRecording: true)
    evaluation.startRecording()
    let outcome = evaluate(instance, with: schema, inside: enclosingSchemas, in: &evaluation)
    let recorded = evaluation.finishRecording()

    let log = evaluation.log(endingWith: outcome)
    var locations = InstanceLocations(paths: log.paths, root: (location, instance))
    return SchemaRecording(
      schema: schema.rawSchema,
      instance: instance,
      context: context,
      result: ValidationResult(
        EvaluationReport(
          root: self,
          schema: schema,
          enclosingSchemas: enclosingSchemas,
          instance: instance,
          rootLocation: location,
          instanceLocation: location,
          log: log
        ),
        outcome: outcome
      ),
      children: recorded.map {
        SchemaEvaluation(
          source: .recording(
            SchemaRecording(
              $0,
              in: self,
              paths: log.paths,
              instance: (location, instance),
              locations: &locations
            )
          )
        )
      }
    )
  }
}
