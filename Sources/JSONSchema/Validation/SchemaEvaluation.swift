import Foundation

/// A schema applied to an instance, or to a part of it.
///
/// Builders use this to select branches without validating detached schemas, which would lack the
/// references and formats of the document around them.
package struct SchemaEvaluation: Sendable {
  fileprivate enum Source: Sendable {
    /// Subschemas are looked up and evaluated when someone asks for them. So is the outcome if it
    /// isn't known yet.
    case application(SchemaApplication, outcome: Evaluation.Outcome?)
    /// Everything that the evaluation did.
    case recording(SchemaRecording)
  }

  fileprivate let source: Source

  package var schema: JSONValue {
    switch source {
    case .application(let application, _): application.schema.rawSchema
    case .recording(let recording): recording.schema
    }
  }

  /// The context of the document that the schema was compiled in.
  package var context: Context {
    switch source {
    case .application(let application, _): application.context
    case .recording(let recording): recording.context
    }
  }

  package var instance: JSONValue {
    switch source {
    case .application(let application, _): application.instance
    case .recording(let recording): recording.instance
    }
  }

  /// The evaluation with a known outcome. Finding out about it again later might take as long, or
  /// even lead to another one, if a reference had to be resolved first.
  package var decided: SchemaEvaluation {
    guard case .application(let application, outcome: nil) = source else { return self }
    return SchemaEvaluation(
      source: application.decide().map { .application(application, outcome: $0) }
        ?? .recording(application.recorded)
    )
  }

  package var result: ValidationResult {
    switch decided.source {
    case .application(let application, let outcome):
      application.result(with: outcome.unsafelyUnwrapped)
    case .recording(let recording): recording.result
    }
  }

  /// Where the schema and the instance are, as in the result.
  private var locations: (schema: JSONPointer, instance: JSONPointer) {
    switch source {
    case .application(let application, _):
      (application.schema.location, application.instanceLocation)
    case .recording(let recording):
      (recording.result.keywordLocation, recording.result.instanceLocation)
    }
  }

  /// Whether the schema allows the instance, which takes less time than getting the result.
  package var isValid: Bool {
    switch decided.source {
    case .application(_, let outcome): outcome == .valid
    case .recording(let recording): recording.result.isValid
    }
  }

  /// The result if it isn't valid, which takes less time than getting the result first.
  package var failure: ValidationResult? {
    let evaluation = decided
    return evaluation.isValid ? nil : evaluation.result
  }

  /// The name of the keyword that applied the schema, if it was a reference.
  package var reference: String? {
    switch source {
    case .application(let application, _): application.reference
    case .recording(let recording): recording.reference
    }
  }

  /// The evaluations of all subschemas that the schema applied.
  package var children: [SchemaEvaluation] {
    switch source {
    case .application(let application, _): application.recorded.children
    case .recording(let recording): recording.children
    }
  }

  /// Whether the schema comes from the same document as another one.
  package func isInSameDocument(as other: SchemaEvaluation) -> Bool {
    guard case .application(let application, _) = source,
      case .application(let otherApplication, _) = other.source
    else { return false }
    return application.schema.base === otherApplication.schema.base
  }

  /// Whether the evaluation is of a schema that is equal to another one.
  package func hasSchema(_ schema: JSONValue, comparedBefore matches: inout SchemaMatches) -> Bool {
    switch source {
    case .application(let application, _): matches.contains(application.compiledSchema, schema)
    case .recording(let recording): recording.schema == schema
    }
  }

  /// The evaluation of a schema in the value of a keyword. It has to apply to `instance`, which is
  /// either the same one or its `part`.
  package func child(
    of keyword: any Keyword.Type,
    at member: JSONPointer.Component? = nil,
    appliedTo part: JSONPointer.Component? = nil,
    instance: JSONValue
  ) -> SchemaEvaluation? {
    if case .application(let application, _) = source {
      switch application.subschema(of: keyword, at: member, to: part, ifEqualTo: instance) {
      case .schema(let subschema):
        return SchemaEvaluation(
          source: .application(
            application.applying(subschema, to: instance, at: part),
            outcome: nil
          )
        )
      case .none: return nil
      case .unknown: break
      }
    }
    return recordedChild(of: keyword.name, at: member, appliedTo: part, instance: instance)
  }

  private func recordedChild(
    of keyword: String,
    at member: JSONPointer.Component?,
    appliedTo part: JSONPointer.Component?,
    instance: JSONValue
  ) -> SchemaEvaluation? {
    var (schemaLocation, instanceLocation) = locations
    schemaLocation = schemaLocation.appending(.key(JSONKey(keyword)))
    if let member { schemaLocation = schemaLocation.appending(member) }
    if let part { instanceLocation = instanceLocation.appending(part) }
    return children.first {
      $0.reference == nil
        && $0.locations == (schemaLocation, instanceLocation)
        && $0.instance == instance
    }
  }

  /// The evaluation of the schema that a reference leads to.
  package func target(of keyword: any Keyword.Type, instance: JSONValue) -> SchemaEvaluation? {
    guard case .application(let application, _) = source else {
      return children.first { $0.reference == keyword.name && $0.instance == instance }
    }
    guard application.instance == instance, let target = application.target(of: keyword) else {
      return nil
    }
    return SchemaEvaluation(
      source: .application(
        application.applying(target, to: instance, reference: keyword.name),
        outcome: nil
      )
    )
  }
}

/// Remembers which schemas turned out to be equal to compiled ones.
///
/// Comparing them takes longer than parsing most values with the schema. It also touches the
/// reference counts of everything inside the compiled one, which threads would compete for.
package struct SchemaMatches: Sendable {
  /// The schemas that compiled ones were compared with last.
  private var schemas = NumberTable<JSONValue>()
  /// Keeps the identities of the compiled ones unique.
  private var compiledSchemas: [CompiledSchema] = []

  package init() {}

  fileprivate mutating func contains(
    _ compiledSchema: Unmanaged<CompiledSchema>,
    _ schema: JSONValue
  ) -> Bool {
    let identifier = compiledSchema._withUnsafeGuaranteedRef { ObjectIdentifier($0) }
    if let match = schemas[identifier], match.isCopy(of: schema) { return true }
    let compiledSchema = compiledSchema.takeUnretainedValue()
    guard compiledSchema.rawSchema == schema else { return false }
    schemas.set(schema, for: identifier)
    compiledSchemas.append(compiledSchema)
    return true
  }
}

/// A subschema that was found without evaluating anything.
enum SubschemaApplication {
  /// The schema that contains it keeps it alive.
  case schema(Unmanaged<CompiledSchema>)
  /// The keyword doesn't apply a subschema there.
  case none
  /// That depends on more than the keyword.
  case unknown

  init(_ schema: Unmanaged<CompiledSchema>?) {
    self = if let schema { .schema(schema) } else { .none }
  }
}

/// A schema on the way from the root of a document, and the part of an instance that it applies to.
///
/// The application of the root schema keeps all schemas alive, and every other one keeps the ones
/// around it alive. None of them retains its schema, because threads that parse values with the
/// same schema would compete for the reference counts.
private final class SchemaApplication: Sendable {
  private let ownSchema: Schema?
  /// The version of the context's anchors that the evaluation of the root schema knew.
  private let anchorVersion: Int
  private let rootApplication: Unmanaged<SchemaApplication>?
  let compiledSchema: Unmanaged<CompiledSchema>
  let instance: JSONValue
  /// How the schema around it applied it.
  let reference: String?
  private let parent: SchemaApplication?
  private let part: JSONPointer.Component?
  /// The schemas that evaluations of subschemas start inside of, outermost first. Dynamic
  /// references depend on the resources of these schemas, so there is only one from each, and none
  /// if the targets of all references are known.
  private let schemasInScope: [CompiledSchema]

  /// Creates the application of a whole schema.
  init(root: Schema, instance: JSONValue, anchorVersion: Int) {
    self.ownSchema = root
    self.anchorVersion = anchorVersion
    self.rootApplication = nil
    self.compiledSchema = Unmanaged.passUnretained(root.schema)
    self.instance = instance
    self.reference = nil
    self.parent = nil
    self.part = nil
    self.schemasInScope = root.dependsOnDynamicScope ? [root.schema] : []
  }

  private init(
    _ schema: Unmanaged<CompiledSchema>,
    to instance: JSONValue,
    at part: JSONPointer.Component?,
    reference: String?,
    in parent: SchemaApplication
  ) {
    self.ownSchema = nil
    self.anchorVersion = parent.anchorVersion
    self.rootApplication = parent.rootApplication ?? Unmanaged.passUnretained(parent)
    self.compiledSchema = schema
    self.instance = instance
    self.reference = reference
    self.parent = parent
    self.part = part
    let schemas = parent.schemasInScope
    self.schemasInScope = schema._withUnsafeGuaranteedRef { schema in
      let isResourceInScope = schemas.indices.contains {
        schemas.withBorrowedElement(at: $0) { $0.resource === schema.resource }
      }
      return schemas.isEmpty || isResourceInScope ? schemas : schemas + [schema]
    }
  }

  private var enclosingSchemas: [CompiledSchema] { parent?.schemasInScope ?? [] }

  /// Calls `body` with the schema of the whole document and this one.
  @inline(__always)
  private func withSchemas<Result>(
    _ body: (_ root: Schema, _ schema: CompiledSchema) -> Result
  ) -> Result {
    (rootApplication ?? .passUnretained(self))
      ._withUnsafeGuaranteedRef { root in
        compiledSchema._withUnsafeGuaranteedRef { body(root.ownSchema.unsafelyUnwrapped, $0) }
      }
  }

  var schema: CompiledSchema { compiledSchema.takeUnretainedValue() }

  var context: Context { withSchemas { root, _ in root.context } }

  func applying(
    _ subschema: Unmanaged<CompiledSchema>,
    to instance: JSONValue,
    at part: JSONPointer.Component? = nil,
    reference: String? = nil
  ) -> SchemaApplication {
    SchemaApplication(subschema, to: instance, at: part, reference: reference, in: self)
  }

  var instanceLocation: JSONPointer {
    var path: [JSONPointer.Component] = []
    var application = self
    while let parent = application.parent {
      if let part = application.part { path.append(part) }
      application = parent
    }
    path.reverse()
    return JSONPointer(path: path)
  }

  /// Finds out about the outcome, unless only an evaluation that records everything can do that.
  func decide() -> Evaluation.Outcome? {
    withSchemas { root, schema in
      root.decide(
        instance,
        with: schema,
        inside: enclosingSchemas,
        anchorVersion: anchorVersion
      )?
      .outcome
    }
  }

  var recorded: SchemaRecording {
    withSchemas { root, schema in
      root.recordedEvaluation(
        of: instance,
        at: instanceLocation,
        with: schema,
        inside: enclosingSchemas,
        anchorVersion: anchorVersion
      )
    }
  }

  func result(with outcome: Evaluation.Outcome) -> ValidationResult {
    let location = instanceLocation
    return withSchemas { root, schema in
      ValidationResult(
        EvaluationReport(
          root: root,
          schema: schema,
          enclosingSchemas: enclosingSchemas,
          instance: instance,
          rootLocation: location,
          instanceLocation: location,
          anchorVersion: anchorVersion,
          log: nil
        ),
        outcome: outcome,
        isComplete: true
      )
    }
  }

  /// Finds a schema in the value of a keyword that applies to the instance or to a part of it.
  func subschema(
    of keyword: any Keyword.Type,
    at member: JSONPointer.Component?,
    to part: JSONPointer.Component?,
    ifEqualTo value: JSONValue
  ) -> SubschemaApplication {
    compiledSchema._withUnsafeGuaranteedRef {
      $0.application(of: keyword, at: member, to: part, of: instance, ifEqualTo: value)
    }
  }

  func target(of keyword: any Keyword.Type) -> Unmanaged<CompiledSchema>? {
    withSchemas { root, schema in
      schema.connectedTarget(of: keyword, from: root.schema.resource)
        ?? root.target(
          of: keyword,
          in: schema,
          inside: enclosingSchemas,
          anchorVersion: anchorVersion
        )
    }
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
    instance: InstanceLocations<JSONPointer>.Location,
    locations: inout InstanceLocations<JSONPointer>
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
          rootLocation: instance.name,
          instanceLocation: locations[recorded.path].name,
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
    if isRepeatable, let (outcome, anchorVersion) = decide(instance, with: schema),
      outcome != .incomplete
    {
      return SchemaEvaluation(
        source: .application(
          SchemaApplication(root: self, instance: instance, anchorVersion: anchorVersion),
          outcome: outcome
        )
      )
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
    inside enclosingSchemas: [CompiledSchema] = [],
    anchorVersion: Int? = nil
  ) -> SchemaRecording {
    var evaluation = Evaluation(isRecording: true)
    evaluation.startRecording()
    let outcome = evaluate(
      instance,
      with: schema,
      inside: enclosingSchemas,
      anchorVersion: anchorVersion,
      in: &evaluation
    )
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
