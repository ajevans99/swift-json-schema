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
  var definitionCount: Int { rawSchema.object?[Keywords.Defs.name]?.object?.count ?? 0 }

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
    let table = context.dialect.keywordTable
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

    var inactive = inherited
    if let value = value(table.schema),
      let vocabularies = Keywords.SchemaKeyword.vocabularies(of: value, in: context)
    {
      inactive = table.inactiveKeywords(vocabularies: vocabularies)
    }
    if let value = value(table.vocabulary) {
      inactive = table.inactiveKeywords(
        vocabularies: try Keywords.Vocabulary.vocabularies(in: value, dialect: context.dialect)
      )
    }
    if let inactive { known.subtract(inactive) }

    var resource = base
    if let id = value(table.identifier)?.string,
      let uri = URL(string: id, relativeTo: base.uri)?.absoluteURL
    {
      context.registerIdentifier(
        uri,
        location: .init(document: base.url, pointer: position.pointer)
      )
      resource = SchemaResource(uri: uri)
    }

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

    if case .root(let pointer) = position, pointer.isRoot, !known.contains(table.identifier) {
      context.registerIdentifier(base.uri, location: .init(document: base.url, pointer: pointer))
    }

    var unknownKeywords: ContiguousArray<UnknownKeyword> = []
    if known.count < schemaValue.count {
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
    if let schema = keyword.subschema(at: nil) { return schema.subschema(at: rest) }
    guard let member = rest.first,
      // On the way to a target, any `$id` counts as an identifier, even if it is only the name
      // of a member. Leave that to the reference resolver.
      keyword.value.object?[Keywords.Identifier.name]?.string == nil
    else { return nil }
    return keyword.subschema(at: member)?.subschema(at: rest.dropFirst())
  }

  private func keyword(named name: String) -> (any Keyword)? {
    for keyword in keywords where type(of: keyword).name == name { return keyword }
    return nil
  }

  /// Finds a schema in the value of a keyword that an evaluation applies to an instance, or to a
  /// part of it.
  func application(
    of name: String,
    at member: JSONPointer.Component?,
    to part: JSONPointer.Component?,
    of instance: JSONValue
  ) -> SubschemaApplication {
    guard let keyword = keyword(named: name) else { return .none }
    switch keyword {
    case let properties as Keywords.Properties:
      guard let member, member == part, let schema = properties.subschema(at: member),
        let value = instance.object?[member.key]
      else { return .none }
      return .schema(.passUnretained(schema), instance: value)
    case let items as Keywords.Items where !has(Keywords.PrefixItems.self):
      guard let index = part?.arrayIndex, let elements = instance.array,
        elements.indices.contains(index)
      else { return .none }
      return .schema(.passUnretained(items.subschema), instance: elements[index])
    case let keyword as Keywords.AdditionalProperties where !has(Keywords.PatternProperties.self):
      guard let name = part?.key, keyword.context.propertyNames?.position(of: name) == nil,
        let value = instance.object?[name]
      else { return .none }
      return .schema(.passUnretained(keyword.subschema), instance: value)
    default:
      // Casting to a protocol takes much longer than casting to a class.
      let schema =
        switch keyword {
        case let allOf as Keywords.AllOf: allOf.subschema(at: member)
        case let anyOf as Keywords.AnyOf: anyOf.subschema(at: member)
        case let oneOf as Keywords.OneOf: oneOf.subschema(at: member)
        case let not as Keywords.Not: not.subschema(at: member)
        default: CompiledSchema?.none
        }
      guard part == nil, let schema else { return .unknown }
      return .schema(.passUnretained(schema), instance: instance)
    }
  }

  private func has(_ type: any Keyword.Type) -> Bool { keyword(named: type.name) != nil }

  /// The schema that a reference of the schema leads to, if that is known without an evaluation.
  ///
  /// Dynamic references are only certain to lead there if evaluations start in the same resource.
  func connectedTarget(of name: String, from start: SchemaResource) -> CompiledSchema? {
    let target =
      switch keyword(named: name) {
      case let reference as Keywords.Reference: reference.connectedTarget
      case let reference as Keywords.DynamicReference where resource === start:
        reference.connectedTarget
      default: Unmanaged<CompiledSchema>?.none
      }
    return target?.takeUnretainedValue()
  }

  /// Finds the schema that a reference of the schema leads to.
  func target(of name: String, in evaluation: inout Evaluation) -> CompiledSchema? {
    switch keyword(named: name) {
    case let reference as Keywords.Reference: reference.target(in: &evaluation)
    case let reference as Keywords.DynamicReference: reference.target(in: &evaluation)
    default: nil
    }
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
  /// The location of the schema in terms of its resource's URI.
  var absoluteLocation: URL? { resolvedLocation.url }

  private var resolvedLocation: KeywordContext.Location {
    if let known = resource.synchronized({ knownLocation }) { return known }

    let pointer = position.pointer
    let location = KeywordContext.Location(pointer: pointer, url: resource.location(of: pointer))
    resource.synchronized { knownLocation = location }
    return location
  }

  // Only boolean schemas fail themselves. Others do through their keywords.

  func issue(with instance: JSONValue, detail: Int) -> ValidationIssue {
    .keywordFailure(keyword: "boolean", errors: [])
  }

  func makeError(
    _ failure: EvaluationLog.Failure,
    at instanceLocation: InstanceLocations.Location,
    causes: [ValidationError]
  ) -> ValidationError {
    let location = resolvedLocation
    return ValidationError(
      keyword: "boolean",
      message: "",
      keywordLocation: location.pointer,
      absoluteKeywordLocation: location.url,
      instanceLocation: instanceLocation.pointer
    )
  }
}
