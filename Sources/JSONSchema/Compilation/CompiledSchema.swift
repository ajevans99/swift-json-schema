import Foundation

/// A schema, or a schema inside another one, in the form that evaluations use.
///
/// Threads that evaluate the same schema share it, so evaluations avoid retaining any part of it.
final class CompiledSchema: Sendable {
  let rawSchema: JSONValue
  let context: Context
  let position: SchemaPosition
  /// The resource around the schema, which its own `$id` is relative to.
  let base: SchemaResource
  /// The resource that the schema belongs to, which it may be the root of.
  let resource: SchemaResource
  let keywords: [any Keyword]
  /// Whether a keyword applies another schema to the same instance, as every step of a reference
  /// loop must.
  let appliesInPlace: Bool

  /// What may keep evaluations from having an outcome.
  let risks: EvaluationRisks

  /// What a boolean schema says about every instance.
  private let verdict: Bool?
  /// Keywords without a definition, which are annotations with their own value, sorted by name.
  private let unknownKeywords: ContiguousArray<UnknownKeyword>
  /// What the instance has to be for the keywords before and after it to matter.
  private let types: TypeSet
  /// The keywords that only look at the instance, apart from `type`.
  private let checks: BorrowedList<TypedCheck>
  /// The other keywords that affect the outcome, in the order that evaluation needs them.
  private let otherKeywords: BorrowedList<TypedKeyword>
  private let allowsNoMatches: Bool
  private let countsMatches: Bool
  /// Whether it has `unevaluatedProperties` or `unevaluatedItems`.
  private let dependsOnEvaluatedChildren: Bool

  /// Whether its keywords or those of the schemas inside it may be limited by a vocabulary.
  private let inheritsVocabularies: Bool
  private let limitsVocabularies: Bool

  // Only accessed through `resource.synchronized`.
  nonisolated(unsafe) private var knownLocation: KeywordContext.Location?

  var location: JSONPointer { position.pointer }
  var documentURL: URL { base.url }
  var uri: URL { resource.uri }
  var isBoolean: Bool { verdict != nil }
  var definitionCount: Int {
    rawSchema.object?[context.dialect.keywordTable.definitions]?.object?.count ?? 0
  }

  /// Compiles a schema and everything inside it.
  convenience init(
    _ rawSchema: JSONValue,
    at position: SchemaPosition,
    in base: SchemaResource,
    context: Context,
    inactiveKeywords: KeywordOrders? = nil,
    isFreeOfIdentifiers: Bool = false,
    linker: ReferenceLinker? = nil
  ) throws(SchemaIssue) {
    switch rawSchema {
    case .boolean(let verdict):
      self.init(accepting: verdict, at: position, in: base, context: context)
    case .object(let schemaValue):
      try self.init(
        schemaValue,
        at: position,
        in: base,
        context: context,
        inactiveKeywords: inactiveKeywords,
        isFreeOfIdentifiers: isFreeOfIdentifiers,
        linker: linker
      )
    default:
      throw .schemaShouldBeBooleanOrObject
    }
  }

  init(
    accepting verdict: Bool,
    at position: SchemaPosition,
    in base: SchemaResource,
    context: Context
  ) {
    self.rawSchema = .boolean(verdict)
    self.context = context
    self.position = position
    self.base = base
    self.resource = base
    self.keywords = []
    self.appliesInPlace = false
    self.risks = []
    self.verdict = verdict
    self.unknownKeywords = []
    self.types = verdict ? .all : []
    self.checks = BorrowedList()
    self.otherKeywords = BorrowedList()
    self.allowsNoMatches = false
    self.countsMatches = false
    self.dependsOnEvaluatedChildren = false
    self.inheritsVocabularies = false
    self.limitsVocabularies = false
  }

  private init(
    _ schemaValue: JSONValue.Object,
    at position: SchemaPosition,
    in base: SchemaResource,
    context: Context,
    inactiveKeywords inherited: KeywordOrders?,
    isFreeOfIdentifiers: Bool,
    linker: ReferenceLinker?
  ) throws(SchemaIssue) {
    // Find out which keywords there are, so that they can be compiled in the order of the table.
    let dialect = context.dialect
    let table = dialect.keywordTable
    var known = KeywordOrders()
    // Where they are, so that nobody has to look for them again. Few schemas have more keywords.
    var positions = SIMD64<UInt8>()
    let hasPositions = schemaValue.count <= Int(UInt8.max)
    for (position, name) in schemaValue.keys.enumerated() {
      guard let order = table.order(of: name) else { continue }
      known.insert(order)
      positions[order] = UInt8(truncatingIfNeeded: position)
    }
    func value(_ order: Int) -> JSONValue? {
      guard known.contains(order) else { return nil }
      return hasPositions
        ? schemaValue.values[Int(positions[order])] : schemaValue[table.names[order]]
    }

    // The ones beside such a reference aren't even annotations.
    let isOnlyReference = dialect.referenceOverridesSiblings && known.contains(table.reference)
    if isOnlyReference { known.removeAll(except: table.schema, table.reference) }

    // A schema's own `$vocabulary` has no effect here: it describes schemas that name this one in
    // `$schema`, and is otherwise ignored (JSON Schema Core 2020-12, section 8.1.2).
    var inactive = inherited
    if dialect.hasVocabularies, let value = value(table.schema),
      let vocabulary = Keywords.SchemaKeyword.metaSchemaVocabulary(
        value,
        for: schemaValue,
        at: position,
        in: base,
        context: context
      )
    {
      // Applicators drop a subschema that can't be built, which would accept any instance, so
      // only a whole document is refused. Its error reaches the caller or the `$ref`.
      if position.isRoot { try Keywords.Vocabulary.validate(vocabulary, for: dialect) }
      if let vocabularies = Keywords.Vocabulary.activeVocabularies(in: vocabulary) {
        inactive = table.inactiveKeywords(vocabularies: vocabularies)
      }
    }
    if let inactive { known.subtract(inactive) }

    let ownResource = value(table.identifier)
      .flatMap {
        table.identifierType.declareResource($0, at: position, in: base, context: context)
      }
    let resource = ownResource ?? base

    let keywordContext = KeywordContext(
      context: context,
      position: position,
      resource: resource,
      inactiveKeywords: inactive,
      isFreeOfIdentifiers: isFreeOfIdentifiers,
      linker: linker
    )
    var keywords: [any Keyword] = []
    keywords.reserveCapacity(known.count)
    var types = TypeSet.all
    var checks = BorrowedList<TypedCheck>()
    var otherKeywords = BorrowedList<TypedKeyword>()
    var appliesInPlace = false
    for order in known {
      let type = table.types[order]
      let keyword = type.init(value: value(order)!, context: keywordContext)
      keyword.register()
      keywords.append(keyword)
      if type.appliesInPlace { appliesInPlace = true }

      switch keyword.role {
      case .informative: break
      case .check(let check):
        if let keyword = check as? Keywords.TypeKeyword {
          types = keyword.types
        } else {
          checks.append(TypedCheck(check), capacity: known.count)
        }
      case .other(let risks):
        keywordContext.add(risks)
        otherKeywords.append(TypedKeyword(keyword), capacity: known.count)
      }
    }

    if position.isRoot, ownResource == nil {
      context.registerIdentifier(
        base.uri,
        location: .init(document: base.url, pointer: position.pointer)
      )
    }

    var unknownKeywords: ContiguousArray<UnknownKeyword> = []
    if known.count < schemaValue.count, !isOnlyReference {
      let names = schemaValue.keys.filter { table.order(of: $0).map(known.contains) != true }
      for name in names.sorted() {
        unknownKeywords.append(
          UnknownKeyword(name: name.rawValue, value: schemaValue[name]!, context: keywordContext)
        )
      }
    }

    self.rawSchema = .object(schemaValue)
    self.context = context
    self.position = position
    self.base = base
    self.resource = resource
    self.keywords = keywords
    self.appliesInPlace = appliesInPlace
    self.risks = keywordContext.risks
    self.verdict = nil
    self.unknownKeywords = unknownKeywords
    self.types = types
    self.checks = checks
    self.otherKeywords = otherKeywords
    self.allowsNoMatches = value(table.minContains)?.exactInteger == 0
    self.countsMatches = known.contains(table.minContains) || known.contains(table.maxContains)
    self.dependsOnEvaluatedChildren =
      known.contains(table.unevaluatedItems) || known.contains(table.unevaluatedProperties)
    self.inheritsVocabularies = inherited != nil
    self.limitsVocabularies = inactive != nil
  }

  deinit {
    checks.deallocate()
    otherKeywords.deallocate()
  }

  /// Whether both were compiled from the same place, which can happen more than once.
  @inline(__always)
  func isSameSchema(as other: CompiledSchema) -> Bool {
    // Resources belong to a single compilation, which compiles every schema once.
    self === other || base !== other.base && isCompiled(fromSamePlaceAs: other)
  }

  @inline(never)
  private func isCompiled(fromSamePlaceAs other: CompiledSchema) -> Bool {
    position.isSame(as: other.position) && base.url == other.base.url
      && context.sharesStorage(with: other.context)
  }

  /// Whether compiling the schema separately, with some base URI, would yield the same.
  func isEquivalent(toCompilationWith baseURI: URL) -> Bool { base.uri == baseURI }

  /// The schema that a pointer leads to from this one, if compiling it separately would yield
  /// the same.
  func subschema(at path: ArraySlice<JSONPointer.Component>) -> CompiledSchema? {
    guard let name = path.first?.key.rawValue else { return inheritsVocabularies ? nil : self }
    // References aren't subject to the vocabularies of the schemas around their target.
    guard !limitsVocabularies,
      let keyword = keywords.first(where: { type(of: $0).name == name })
        as? any SubschemaContainer
    else { return nil }

    let rest = path.dropFirst()
    if let schema = keyword.subschema(at: nil) {
      return schema.takeUnretainedValue().subschema(at: rest)
    }
    guard let member = rest.first,
      // On the way to a target, any `$id` counts as an identifier, even if it is only the name
      // of a member. Leave that to the reference resolver.
      keyword.value.object?[Keywords.Identifier.name]?.string == nil
    else { return nil }
    return keyword.subschema(at: member)?.takeUnretainedValue().subschema(at: rest.dropFirst())
  }

  /// A keyword that affects the outcome.
  @inline(__always)
  private func keyword<Definition: Keyword>(
    ofType type: Definition.Type
  ) -> Unmanaged<Definition>? {
    for index in 0 ..< otherKeywords.count {
      if let keyword = otherKeywords[index].keyword(ofType: type) { return keyword }
    }
    return nil
  }

  /// Finds a schema in the value of a keyword that an evaluation applies to an instance, or to a
  /// part of it, which has to equal the given value.
  func application(
    of type: any Keyword.Type,
    at member: JSONPointer.Component?,
    to part: JSONPointer.Component?,
    of instance: JSONValue,
    ifEqualTo value: JSONValue
  ) -> SubschemaApplication {
    if type == Keywords.Properties.self {
      guard let member, member == part, case .object(let members) = instance,
        members[member.key] == value
      else { return .none }
      return SubschemaApplication(
        keyword(ofType: Keywords.Properties.self)?
          ._withUnsafeGuaranteedRef { $0.subschema(at: member) }
      )
    }
    if type == Keywords.Items.self, keyword(ofType: Keywords.PrefixItems.self) == nil {
      guard let index = part?.arrayIndex, case .array(let elements) = instance,
        elements.indices.contains(index), elements[index] == value
      else { return .none }
      guard let items = keyword(ofType: Keywords.Items.self) else {
        // Draft 7 has another keyword with that name.
        return keyword(ofType: Keywords.Draft7.Items.self) == nil ? .none : .unknown
      }
      return .schema(items._withUnsafeGuaranteedRef { .passUnretained($0.subschema) })
    }
    if type == Keywords.AdditionalProperties.self,
      keyword(ofType: Keywords.PatternProperties.self) == nil
    {
      guard let name = part?.key, case .object(let members) = instance, members[name] == value
      else { return .none }
      return SubschemaApplication(
        keyword(ofType: Keywords.AdditionalProperties.self)?
          ._withUnsafeGuaranteedRef {
            $0.context.propertyNames?.position(of: name) == nil
              ? .passUnretained($0.subschema) : nil
          }
      )
    }

    let branch =
      if type == Keywords.OneOf.self {
        branch(of: Keywords.OneOf.self, at: member)
      } else if type == Keywords.AnyOf.self {
        branch(of: Keywords.AnyOf.self, at: member)
      } else if type == Keywords.AllOf.self {
        branch(of: Keywords.AllOf.self, at: member)
      } else if type == Keywords.Not.self {
        branch(of: Keywords.Not.self, at: member)
      } else {
        keywords.contains { Swift.type(of: $0) == type } ? .unknown : SubschemaApplication.none
      }
    guard case .schema = branch else { return branch }
    guard part == nil else { return .unknown }
    return instance == value ? branch : .none
  }

  private func branch<Composition: SubschemaContainer>(
    of type: Composition.Type,
    at member: JSONPointer.Component?
  ) -> SubschemaApplication {
    guard let composition = keyword(ofType: type) else { return .none }
    return composition._withUnsafeGuaranteedRef { $0.subschema(at: member) }
      .map(SubschemaApplication.schema) ?? .unknown
  }

  /// The schema that a reference of the schema leads to, if that is known without an evaluation.
  ///
  /// Dynamic references are only certain to lead there if evaluations start in the same resource.
  func connectedTarget(
    of type: any Keyword.Type,
    from start: SchemaResource
  ) -> Unmanaged<CompiledSchema>? {
    if type == Keywords.Reference.self {
      return keyword(ofType: Keywords.Reference.self)?
        ._withUnsafeGuaranteedRef { $0.connectedTarget }
    }
    if type == Keywords.DynamicReference.self, resource === start {
      return keyword(ofType: Keywords.DynamicReference.self)?
        ._withUnsafeGuaranteedRef { $0.connectedTarget }
    }
    return nil
  }

  /// Visits each keyword to serialize, in registration order. This includes the siblings a draft 7
  /// `$ref` overrides: they are never evaluated, but references can point into them.
  func forEachSerializedKeyword(_ body: (String, JSONValue) throws -> Void) rethrows {
    let dialect = context.dialect
    guard dialect.referenceOverridesSiblings, case .object(let members) = rawSchema,
      members[JSONKey(Keywords.Reference.name)] != nil
    else {
      for keyword in keywords { try body(type(of: keyword).name, keyword.value) }
      return
    }
    for name in dialect.keywordTable.names {
      if let value = members[name] { try body(name.rawValue, value) }
    }
  }

  /// Finds the schema that a reference of the schema leads to.
  func target(
    of type: any Keyword.Type,
    in evaluation: inout Evaluation
  ) -> Unmanaged<CompiledSchema>? {
    if type == Keywords.Reference.self {
      return keyword(ofType: Keywords.Reference.self)?.takeUnretainedValue()
        .target(in: &evaluation)
    }
    if type == Keywords.DynamicReference.self {
      return keyword(ofType: Keywords.DynamicReference.self)?.takeUnretainedValue()
        .target(in: &evaluation)
    }
    return nil
  }

  func evaluate(_ instance: JSONValue, in evaluation: inout Evaluation) -> Evaluation.Outcome {
    guard !evaluation.isRecording else { return record(instance, in: &evaluation) }

    let isAccepted = accepts(instance)
    if !isAccepted {
      let outcome = evaluation.fail(self)
      if otherKeywords.isEmpty || evaluation.canStop(afterFailureDespite: risks) { return outcome }
    }
    if otherKeywords.isEmpty { return .valid }

    // Only references depend on the dynamic scope.
    guard dependsOnEvaluatedChildren || risks.contains(.references) else {
      return applyOtherKeywords(to: instance, isAccepted: isAccepted, in: &evaluation)
    }
    let scope = evaluation.dynamicScope.enter(self)
    let evaluated = evaluation.startTracking(if: dependsOnEvaluatedChildren)
    let outcome = applyOtherKeywords(to: instance, isAccepted: isAccepted, in: &evaluation)
    evaluation.stopTracking(dependsOnEvaluatedChildren, after: evaluated)
    evaluation.dynamicScope.leave(to: scope)
    return outcome
  }

  /// Whether the instance satisfies all keywords that only depend on it.
  @inline(__always)
  private func accepts(_ instance: JSONValue) -> Bool {
    guard types.contains(typeOf: instance) else { return false }
    // Loop over the properties themselves. Passing them on would retain them.
    for index in 0 ..< checks.count where !checks[index].accepts(instance) { return false }
    return true
  }

  private func applyOtherKeywords(
    to instance: JSONValue,
    isAccepted: Bool,
    in evaluation: inout Evaluation
  ) -> Evaluation.Outcome {
    var siblings = SiblingResults(allowsNoMatches: allowsNoMatches, countsMatches: countsMatches)
    var outcome = isAccepted ? Evaluation.Outcome.valid : .invalid
    for index in 0 ..< otherKeywords.count {
      let result = otherKeywords[index].evaluate(instance, beside: &siblings, in: &evaluation)
      guard result != .valid else { continue }
      outcome = result
      if result == .incomplete || evaluation.canStop(afterFailureDespite: risks) { break }
    }
    return outcome
  }

  /// Applies all keywords, so that the evaluation finds out about every failure and annotation.
  private func record(
    _ instance: JSONValue,
    in evaluation: inout Evaluation
  ) -> Evaluation.Outcome {
    if let verdict { return verdict ? .valid : evaluation.fail(self) }

    let scope = evaluation.dynamicScope.enter(self)
    let evaluated = evaluation.startTracking(if: dependsOnEvaluatedChildren)
    var siblings = SiblingResults(allowsNoMatches: allowsNoMatches, countsMatches: countsMatches)
    var outcome = Evaluation.Outcome.valid
    for keyword in keywords {
      let result = keyword.evaluate(instance, beside: &siblings, in: &evaluation)
      if result != .valid { outcome = result }
      if result == .incomplete { break }
    }
    for keyword in unknownKeywords { evaluation.annotate(keyword) }
    evaluation.stopTracking(dependsOnEvaluatedChildren, after: evaluated)
    evaluation.dynamicScope.leave(to: scope)
    return outcome
  }
}

extension CompiledSchema: FailureSource {
  /// The location of the schema, whose URL is in terms of its resource's.
  var resolvedLocation: KeywordContext.Location {
    if let known = resource.synchronized({ knownLocation }) { return known }

    let pointer = position.pointer
    let location = KeywordContext.Location(pointer: pointer, url: resource.location(of: pointer))
    resource.synchronized { knownLocation = location }
    return location
  }

  // Only boolean schemas fail themselves. Others do through their keywords.

  var errorKeyword: KeywordIdentifier { "boolean" }

  func errorLocation(for reason: EvaluationLog.Failure.Reason) -> KeywordContext.Location {
    resolvedLocation
  }

  func issue(with instance: JSONValue, detail: Int) -> ValidationIssue {
    .keywordFailure(keyword: "boolean", errors: [])
  }

  func describe(
    _ reason: EvaluationLog.Failure.Reason,
    of instance: JSONValue,
    causes: [ValidationError]
  ) -> (message: String, errors: [ValidationError]?) { ("", nil) }
}
