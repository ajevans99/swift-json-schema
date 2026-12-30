import Foundation

public struct Schema: ValidatableSchema {
  let schema: any ValidatableSchema
  let rawSchema: JSONValue
  let location: JSONPointer
  let context: Context
  let documentURL: URL

  public init(
    rawSchema: JSONValue,
    location: JSONPointer = .init(),
    context: Context,
    baseURI: URL = URL(string: "https://swift-json-schema.invalid/in-memory")!
  ) throws(SchemaIssue) {
    self.rawSchema = rawSchema
    self.location = location

    let documentURL = baseURI.withoutFragment ?? baseURI
    self.documentURL = documentURL
    let isFirst = context.registerDocument(rawSchema, at: documentURL)
    let resourceDialect =
      Self.declaredResourceDialect(
        in: rawSchema,
        isDocumentRoot: location.isRoot,
        baseURI: baseURI
      ) ?? context.dialect
    let resourceContext = context.scoped(
      to: resourceDialect,
      establishingDefault: isFirst && location.isRoot
    )
    self.context = resourceContext

    let context = resourceContext.borrowing()
    switch rawSchema {
    case .boolean(let boolValue):
      self.schema = BooleanSchema(
        schemaValue: boolValue,
        location: location,
        context: context,
        documentURL: documentURL
      )
    case .object(let schemaDict):
      self.schema = try ObjectSchema(
        schemaValue: schemaDict,
        location: location,
        context: context,
        baseURI: baseURI,
        documentURL: documentURL
      )
    default:
      throw .schemaShouldBeBooleanOrObject
    }
  }

  /// Only a document root or a non-fragment resource identifier can declare
  /// another dialect. An ordinary subschema inherits its containing resource.
  static func declaredResourceDialect(
    in rawSchema: JSONValue,
    isDocumentRoot: Bool,
    baseURI: URL
  ) -> Dialect? {
    guard let object = rawSchema.object else { return nil }
    if !isDocumentRoot {
      guard let id = object["$id"]?.string, !id.hasPrefix("#"),
        URL(string: id, relativeTo: baseURI) != nil
      else { return nil }
    }
    return object["$schema"]?.string.flatMap(Dialect.init(uri:))
  }

  public init(
    instance: String,
    dialect: Dialect = .draft2020_12,
    remoteSchemas: [String: JSONValue] = [:],
    formatValidators: [any FormatValidator] = []
  ) throws {
    try self.init(
      rawSchema: JSONValue.parse(instance),
      context: .init(
        dialect: dialect,
        remoteSchema: remoteSchemas,
        formatValidators: formatValidators
      )
    )
  }

  @available(*, deprecated, message: "Omit decoder: to preserve JSON number precision.")
  public init(
    instance: String,
    dialect: Dialect = .draft2020_12,
    decoder: JSONDecoder,
    remoteSchemas: [String: JSONValue] = [:],
    formatValidators: [any FormatValidator] = []
  ) throws {
    let value = try decoder.decode(JSONValue.self, from: Data(instance.utf8))
    try self.init(
      rawSchema: value,
      context: .init(
        dialect: dialect,
        remoteSchema: remoteSchemas,
        formatValidators: formatValidators
      )
    )
  }

  init(
    schema: any ValidatableSchema,
    rawSchema: JSONValue? = nil,
    location: JSONPointer,
    context: Context,
    documentURL: URL = URL(string: "https://swift-json-schema.invalid/in-memory")!
  ) {
    self.schema = schema
    self.rawSchema = rawSchema ?? schema.jsonValue
    self.location = location
    self.context = context
    self.documentURL = documentURL
  }

  func cached(in owner: Context) -> Schema {
    guard context.sharesStorage(with: owner) else { return self }
    return withContext(context.borrowing())
  }

  func retainingContext() -> Schema {
    withContext(context.retaining())
  }

  private func withContext(_ context: Context) -> Schema {
    Schema(
      schema: schema,
      rawSchema: rawSchema,
      location: location,
      context: context,
      documentURL: documentURL
    )
  }

  /// The immutable decision plan already prepared alongside this schema's keywords.
  var preparedDecisionPlan: DecisionPlan? {
    if let boolean = schema as? BooleanSchema { return .boolean(boolean.schemaValue) }
    return (schema as? ObjectSchema)?.decisionPlan
  }

  /// Each call starts an independent evaluation, including calls made reentrantly
  /// by a custom format validator. Nested schema references retain their caller's scope.
  public func validate(_ instance: JSONValue, at location: JSONPointer) -> ValidationResult {
    SchemaEvaluation.withoutRecording {
      Context.withFreshEvaluation { validateSubschema(instance, at: location) }
    }
  }

  func validateSubschema(_ instance: JSONValue, at location: JSONPointer) -> ValidationResult {
    withExtendedLifetime(context) {
      SchemaEvaluation.record(self, instance: instance) { schema.validate(instance, at: location) }
    }
  }

  func validate(
    _ instance: JSONValue,
    at location: JSONPointer,
    annotations: inout AnnotationContainer
  ) -> ValidationResult {
    withExtendedLifetime(context) {
      SchemaEvaluation.record(self, instance: instance) {
        (schema as? ObjectSchema)?.validate(instance, at: location, annotations: &annotations)
          ?? schema.validate(instance, at: location)
      }
    }
  }

  /// Validates this schema against its dialect's meta-schema.
  ///
  /// This method loads the meta-schema for the dialect used by this schema
  /// and validates the schema's raw JSON representation against it.
  ///
  /// - Returns: A `ValidationResult` indicating whether the schema is valid
  ///   according to its meta-schema.
  /// - Throws: An error if the meta-schema cannot be loaded.
  ///
  /// Example:
  /// ```swift
  /// let schema = try Schema(instance: """
  ///   {
  ///     "type": "object",
  ///     "properties": {
  ///       "name": { "type": "string" }
  ///     }
  ///   }
  ///   """)
  /// let result = try schema.validateAgainstMetaSchema()
  /// print(result.isValid) // true
  /// ```
  public func validateAgainstMetaSchema() throws -> ValidationResult {
    let metaSchema = try context.dialect.loadMetaSchema()
    return metaSchema.validate(rawSchema)
  }
}

package struct BooleanSchema: ValidatableSchema {
  let schemaValue: Bool
  let location: JSONPointer
  let context: Context
  let documentURL: URL
  private let cache: SchemaCache

  package init(
    schemaValue: Bool,
    location: JSONPointer,
    context: Context,
    documentURL: URL = URL(string: "https://swift-json-schema.invalid/in-memory")!
  ) {
    self.schemaValue = schemaValue
    self.location = location
    self.context = context
    self.documentURL = documentURL
    cache = SchemaCache(
      preparesLocations: context.preparesDiagnosticLocations,
      retainsLegacyCache: !context.isIsolatedDiagnosticPreparation
    )
    context.registerDiagnosticLocations(
      cache: cache,
      location: location,
      baseURI: documentURL,
      documentURL: documentURL,
      keywordNames: []
    )
  }

  package func validate(_ instance: JSONValue, at location: JSONPointer) -> ValidationResult {
    let absoluteLocation: URL?
    if let prepared = cache.frozenSelfLocation() {
      absoluteLocation = prepared
    } else if context.isFrozenDiagnosticEvaluation {
      absoluteLocation = context.absoluteLocation(for: self.location, relativeTo: documentURL)
    } else {
      absoluteLocation = cache.selfLocation {
        context.absoluteLocation(for: self.location, relativeTo: documentURL)
      }
    }
    return ValidationResult(
      valid: schemaValue,
      keywordLocation: self.location,
      absoluteKeywordLocation: absoluteLocation,
      instanceLocation: location,
      errors: schemaValue
        ? []
        : [
          .init(
            keyword: "boolean",
            message: "",
            keywordLocation: self.location,
            absoluteKeywordLocation: absoluteLocation,
            instanceLocation: location
          )
        ]
    )
  }

  package func asSchema() -> Schema {
    .init(schema: self, location: location, context: context, documentURL: documentURL)
  }
}

package struct ObjectSchema: ValidatableSchema {
  let schemaValue: JSONValue.Object
  let location: JSONPointer
  let context: Context
  var keywords: [any Keyword] { plan.steps.map { $0.invocation.keyword } }
  var keywordSteps: [KeywordStep] { plan.steps }
  var keywordCount: Int { plan.steps.count }
  private let unknownKeywords: [String]
  /// Whether this schema has a draft 7 `$ref`, which causes its sibling keywords to be ignored.
  private let referenceOverridesSiblings: Bool
  /// Whether a keyword applies another schema to the same instance, as every step of a
  /// reference loop must.
  let appliesInPlace: Bool
  let uri: URL?
  let documentURL: URL
  /// Name and base URI for any `$dynamicAnchor` declared on this schema.
  let dynamicAnchorInfo: (name: String, baseURI: URL)?
  private let cache: SchemaCache
  private let plan: KeywordPlan
  let decisionPlan: DecisionPlan?
  private let preparedAbsoluteLocation: URL?

  package init(
    schemaValue: JSONValue.Object,
    location: JSONPointer,
    context: Context,
    baseURI: URL = URL(string: "https://swift-json-schema.invalid/in-memory")!,
    documentURL: URL = URL(string: "https://swift-json-schema.invalid/in-memory")!
  ) throws(SchemaIssue) {
    self.schemaValue = schemaValue
    self.location = location
    self.context = context
    self.documentURL = documentURL
    let dialect = context.dialect
    // Draft 7 ignores every sibling of `$ref`, so they are neither validated nor annotated.
    let referenceOverridesSiblings =
      dialect.referenceOverridesSiblings && schemaValue[Keywords.Reference.name] != nil
    self.referenceOverridesSiblings = referenceOverridesSiblings
    let (processedURI, plan, dynamicAnchorInfo, cache) = try Self.collectKeywords(
      from: schemaValue,
      location: location,
      context: context,
      dialect: dialect,
      referenceOverridesSiblings: referenceOverridesSiblings,
      baseURI: baseURI,
      documentURL: documentURL
    )
    self.plan = plan
    self.decisionPlan =
      context.preparesDecisionPlan
      ? DecisionPlan(
        .object(schemaValue),
        steps: plan.steps,
        allowsDefinitions: location.isRoot,
        dialect: dialect,
        allowsRootIdentity: Self.canPrepareRootIdentity(
          schemaValue: schemaValue,
          location: location,
          context: context,
          processedURI: processedURI
        ),
        allowsInertFormat: context.formatValidators.isEmpty
      ) : nil
    let knownKeywords = Set(plan.steps.lazy.map(\.name))
    self.appliesInPlace = !knownKeywords.isDisjoint(
      with: dialect == .draft7 ? Self.draft7InPlaceKeywords : Self.inPlaceKeywords
    )
    self.unknownKeywords =
      referenceOverridesSiblings
      ? []
      : schemaValue.keys.filter { !knownKeywords.contains($0.rawValue) }.sorted().map(\.rawValue)
    self.uri = processedURI
    self.preparedAbsoluteLocation =
      context.preparesDecisionPlan
      ? context.absoluteLocation(for: location, relativeTo: processedURI ?? documentURL)
      : nil
    self.dynamicAnchorInfo = dynamicAnchorInfo
    self.cache = cache
  }

  /// Root identity does not affect pure decisions once the standard dialect
  /// and concrete resource registered by the compiler agree. Embedded IDs
  /// and custom meta-schemas still require the complete evaluator.
  static func canPrepareRootIdentity(
    schemaValue: JSONValue.Object,
    location: JSONPointer,
    context: Context,
    processedURI: URL?,
    supportsResourceURI: (URL) -> Bool = { uri in
      (uri.scheme == "http" || uri.scheme == "https")
        && uri.host != nil && uri.fragment == nil && uri.query == nil
        && Dialect(uri: uri.absoluteString) == nil
    }
  ) -> Bool {
    guard location.isRoot else { return false }
    if let declaration = schemaValue["$schema"] {
      guard let uri = declaration.string, Dialect(uri: uri) == context.dialect,
        context.remoteSchemaStorage[uri] == nil
      else { return false }
    }
    guard let identifier = schemaValue["$id"] else { return true }
    guard let id = identifier.string, !id.isEmpty, !id.hasPrefix("#"),
      let uri = processedURI, supportsResourceURI(uri),
      !context.isAmbiguousResource(uri),
      let resource = context.resourceLocation(for: uri),
      resource.identifier.pointer.isRoot,
      resource.identifier.dialect == context.dialect,
      resource.document?.rawSchema == .object(schemaValue)
    else { return false }
    return true
  }

  private static let inPlaceKeywords: Set<String> = [
    Keywords.Reference.name,
    Keywords.DynamicReference.name,
    Keywords.AllOf.name,
    Keywords.AnyOf.name,
    Keywords.OneOf.name,
    Keywords.Not.name,
    Keywords.If.name,
    Keywords.DependentSchemas.name,
  ]

  /// Draft 2020-12 reserves `dependencies`; draft 7 applies its schemas in place.
  private static let draft7InPlaceKeywords = inPlaceKeywords.union([
    Keywords.Draft7.Dependencies.name
  ])

  private static func collectKeywords(
    from schemaValue: JSONValue.Object,
    location: JSONPointer,
    context: Context,
    dialect: Dialect,
    referenceOverridesSiblings: Bool,
    baseURI: URL,
    documentURL: URL
  ) throws(SchemaIssue) -> (
    processedURI: URL?,
    plan: KeywordPlan,
    dynamicAnchorInfo: (name: String, baseURI: URL)?,
    cache: SchemaCache
  ) {
    var plan = KeywordPlan(schemaValue: schemaValue)
    var processedURI = baseURI

    var dynamicAnchorInfo: (name: String, baseURI: URL)? = nil

    var didProcessIdentiferKeyword = false
    // Keywords created under the same base URI share memoized absolute locations.
    var locations = SchemaCache(
      preparesLocations: context.preparesDiagnosticLocations,
      retainsLegacyCache: !context.isIsolatedDiagnosticPreparation
    )

    var activeVocabularies = dialect.hasVocabularies ? context.activeVocabularies : nil

    // A resource with its own $schema starts a new vocabulary scope. An ordinary
    // subschema inherits the containing resource's vocabulary selection.
    if schemaValue[Keywords.SchemaKeyword.name]?.string != nil,
      location.isRoot
        || schemaValue[Keywords.Identifier.name]?.string.map({ !$0.hasPrefix("#") }) == true
    {
      activeVocabularies = nil
    }

    // First pass: Process $schema to inherit metaschema vocabularies
    if let schemaKeywordValue = schemaValue[Keywords.SchemaKeyword.name] {
      let keywordLocation = location.appending(.key(Keywords.SchemaKeyword.name))
      let schemaKeyword = Keywords.SchemaKeyword(
        value: schemaKeywordValue,
        context: .init(
          location: keywordLocation,
          context: context,
          uri: processedURI,
          locations: locations
        )
      )
      plan.append(schemaKeyword)

      if dialect.hasVocabularies,
        let vocabulary = schemaKeyword.metaSchemaVocabulary(for: schemaValue)
      {
        // Applicators drop a subschema that can't be built, which would accept any instance, so
        // only a whole document is refused. Its error reaches the caller or the `$ref`.
        if location.isRoot { try vocabulary.validateVocabularies() }
        activeVocabularies = vocabulary.getActiveVocabularies() ?? activeVocabularies
      }
    }

    // This schema's own `$vocabulary` has no effect here: it describes schemas that name this one
    // in `$schema`, and is otherwise ignored (JSON Schema Core 2020-12, section 8.1.2).
    let availableKeywords = dialect.keywords(activeVocabularies: activeVocabularies)

    return context.withActiveVocabularies(activeVocabularies) {
      // Second pass: Process all other keywords using filtered keyword list
      for keywordType in availableKeywords where schemaValue[keywordType.name] != nil {
        // Skip `$schema` as it's already processed
        if keywordType.name == Keywords.SchemaKeyword.name { continue }
        if referenceOverridesSiblings && keywordType.name != Keywords.Reference.name { continue }

        let value = schemaValue[keywordType.name]!
        let keywordLocation = location.appending(.key(keywordType.name))
        let keyword = keywordType.init(
          value: value,
          context: .init(
            location: keywordLocation,
            context: context,
            uri: processedURI,
            locations: locations
          )
        )
        plan.append(keyword)

        if let identifier = keyword as? (any IdentifierKeyword) {
          identifier.processIdentifier()

          if let resourceURI = identifier.processSubschema(baseURI: baseURI) {
            // Both supported dialects put the ignored core keywords before
            // the resource identifier. They never produce runtime diagnostic
            // locations. Avoid retaining a second table for those keys; if a
            // dialect ever adds an evaluating keyword here, keep its table.
            if plan.steps.contains(where: {
              if case .ignored = $0.invocation { return false }
              return true
            }) {
              context.registerDiagnosticLocations(
                cache: locations,
                location: location,
                baseURI: processedURI,
                documentURL: documentURL,
                keywordNames: schemaValue.keys.map(\.rawValue)
              )
            }
            processedURI = resourceURI
            didProcessIdentiferKeyword = true
            locations = SchemaCache(
              preparesLocations: context.preparesDiagnosticLocations,
              retainsLegacyCache: !context.isIsolatedDiagnosticPreparation
            )
          }
          if let dynamic = identifier as? Keywords.DynamicAnchor, let name = dynamic.value.string {
            dynamicAnchorInfo = (name, processedURI)
          }
        }
      }

      if location.isRoot && !didProcessIdentiferKeyword {
        let documentURL = baseURI.withoutFragment ?? baseURI
        context.registerIdentifier(
          baseURI,
          location: .init(document: documentURL, pointer: location, dialect: dialect)
        )
      }

      context.registerDiagnosticLocations(
        cache: locations,
        location: location,
        baseURI: processedURI,
        documentURL: documentURL,
        dynamicAnchorInfo: dynamicAnchorInfo,
        keywordNames: diagnosticLocationNames(
          schemaValue,
          plan: plan,
          dialect: dialect,
          referenceOverridesSiblings: referenceOverridesSiblings
        )
      )
      return (processedURI, plan, dynamicAnchorInfo, locations)
    }
  }

  /// Adjacent annotation lookups use the same resource pointer even when
  /// the producer keyword is absent. Prepare those common misses as well.
  private static func diagnosticLocationNames(
    _ schema: JSONValue.Object,
    plan: KeywordPlan,
    dialect: Dialect,
    referenceOverridesSiblings: Bool
  ) -> [String] {
    if referenceOverridesSiblings { return [Keywords.Reference.name] }
    let ignored = Set(
      plan.steps.compactMap { step -> JSONKey? in
        if case .ignored = step.invocation { return JSONKey(step.name) }
        return nil
      }
    )
    var names = schema.keys.filter { !ignored.contains($0) }.map(\.rawValue)
    func include(_ name: String) {
      if schema[name] == nil { names.append(name) }
    }
    if schema[Keywords.AdditionalProperties.name] != nil {
      include(Keywords.Properties.name)
      include(Keywords.PatternProperties.name)
    }
    if dialect == .draft2020_12 {
      if schema[Keywords.Items.name] != nil { include(Keywords.PrefixItems.name) }
      if schema[Keywords.MinContains.name] != nil || schema[Keywords.MaxContains.name] != nil {
        include(Keywords.Contains.name)
      }
    } else if schema[Keywords.Draft7.AdditionalItems.name] != nil {
      include(Keywords.Draft7.Items.name)
    }
    return names
  }

  /// Visits each keyword to serialize, in registration order. This includes the siblings a draft 7
  /// `$ref` overrides: they are never evaluated, but references can point into them.
  func forEachSerializedKeyword(_ body: (String, JSONValue) throws -> Void) rethrows {
    guard referenceOverridesSiblings else {
      for step in plan.steps { try body(step.name, step.invocation.keyword.value) }
      return
    }
    for keywordType in context.dialect.keywords {
      if let value = schemaValue[keywordType.name] { try body(keywordType.name, value) }
    }
  }

  package func validate(_ instance: JSONValue, at location: JSONPointer) -> ValidationResult {
    var annotations = AnnotationContainer()
    return validate(instance, at: location, annotations: &annotations)
  }

  package func validate(
    _ instance: JSONValue,
    at location: JSONPointer,
    annotations: inout AnnotationContainer
  ) -> ValidationResult {
    // A prepared decision plan certifies that every descendant is independent
    // of dynamic scope and custom format callbacks. The full diagnostic path
    // still runs all keywords, but need not consult the mutable anchor cache.
    if decisionPlan != nil {
      return validateKeywords(instance, at: location, annotations: &annotations)
    }
    if let scopes = cache.frozenDynamicScopes() {
      if scopes.isEmpty {
        return validateKeywords(instance, at: location, annotations: &annotations)
      }
      return context.withFrozenDynamicScopes(scopes) {
        validateKeywords(instance, at: location, annotations: &annotations)
      }
    }
    if context.isFrozenDiagnosticEvaluation && !context.frozenGraphUsesDynamicScopes {
      return validateKeywords(instance, at: location, annotations: &annotations)
    }

    // Push the dynamic anchors registered for THIS schema's resource (the
    // resource it lives in, identified by its `$id`-resolved `uri`, falling
    // back to the document URL when the schema has no `$id`). This makes the
    // resource's `$dynamicAnchor`s reachable while the schema is on the
    // dynamic scope chain. Anchors from sibling resources (entered via a
    // different `$id`) are NOT visible — that's what the previous
    // implementation got wrong by keying on `documentURL` (always the root
    // document), which conflated all resources in a multi-`$id` document.
    //
    // The lookup key is normalized to never carry a fragment: if the schema's
    // `uri` parses cleanly, we strip its fragment; otherwise we fall back to
    // `documentURL`, which is already fragment-stripped at construction time.
    // We deliberately do NOT fall back to a fragment-bearing `uri`, because
    // `documentDynamicAnchors` is keyed on resource URLs without fragments
    // and a fragment-bearing key would silently miss every anchor.
    let resourceScope: Context.DynamicScope
    if let catalog = context.frozenDiagnosticCatalog {
      let resourceURL = uri?.withoutFragment ?? documentURL
      resourceScope = (catalog.dynamicAnchors[resourceURL] ?? [:])
        .mapValues {
          (document: documentURL, pointer: $0.pointer, baseURI: $0.baseURI)
        }
    } else {
      resourceScope = cache.resourceAnchorScope(version: context.dynamicAnchorVersion) {
        let resourceURL = uri?.withoutFragment ?? documentURL
        return (context.documentDynamicAnchors[resourceURL] ?? [:])
          .mapValues {
            (document: documentURL, pointer: $0.pointer, baseURI: $0.baseURI)
          }
      }
    }

    // Empty scopes cannot satisfy a lookup, so they are not worth a frame.
    var scopes: [Context.DynamicScope] = []
    if !resourceScope.isEmpty { scopes.append(resourceScope) }

    if let dynamicAnchorInfo {
      // A schema-level `$dynamicAnchor` overrides the document entry while this schema validates.
      scopes.append([
        dynamicAnchorInfo.name: (
          document: self.documentURL,
          pointer: self.location,
          baseURI: dynamicAnchorInfo.baseURI
        )
      ])
    }

    guard !scopes.isEmpty else {
      return validateKeywords(instance, at: location, annotations: &annotations)
    }
    return context.withDynamicScopes(scopes) {
      validateKeywords(instance, at: location, annotations: &annotations)
    }
  }

  private func validateKeywords(
    _ instance: JSONValue,
    at location: JSONPointer,
    annotations: inout AnnotationContainer
  ) -> ValidationResult {
    var errors: [ValidationError] = []
    var evaluationErrors: [ValidationError] = []
    var ifResult: Bool?
    for step in plan.steps {
      do throws(ValidationIssue) {
        switch step.invocation {
        case .condition(let condition):
          ifResult = try condition.evaluate(instance, at: location, using: &annotations)
        case .then(let then):
          try then.validate(instance, at: location, using: &annotations, condition: ifResult)
        case .otherwise(let elseKeyword):
          try elseKeyword.validate(instance, at: location, using: &annotations, condition: ifResult)
        case .contains(let contains):
          try contains.validate(
            instance,
            at: location,
            using: &annotations,
            minContainsIsZero: plan.minContainsIsZero
          )
        case .reference(let reference):
          try reference.validate(
            instance,
            at: location,
            using: &annotations,
            with: context,
            baseURI: uri
          )
        case .applicator(let applicator):
          try applicator.validate(instance, at: location, using: &annotations)
        case .format(let format):
          try format.validate(instance, at: location, using: annotations)
          annotations.insert(keyword: format, at: location, value: format.value)
        case .assertion(let assertion):
          try assertion.validate(instance, at: location, using: annotations)
        case .metadata(let metadata):
          metadata.recordAnnotation(at: location, using: &annotations)
        case .content(let content, let annotates):
          if annotates, case .string = instance {
            annotations.insert(keyword: content, at: location, value: content.value)
          }
        case .ignored:
          continue
        }
      } catch {
        let keywordName = step.name
        let keywordLocation = self.location.appending(.key(keywordName))
        let absoluteKeywordLocation = absoluteKeywordLocation(for: keywordName)
        if let messages = error.missingPropertyMessages {
          for message in messages {
            errors.append(
              ValidationError(
                keyword: keywordName,
                message: message,
                keywordLocation: keywordLocation,
                absoluteKeywordLocation: absoluteKeywordLocation,
                instanceLocation: location
              )
            )
          }
          continue
        }
        let validationError = error.makeValidationError(
          keyword: keywordName,
          keywordLocation: keywordLocation,
          absoluteKeywordLocation: absoluteKeywordLocation,
          instanceLocation: location
        )
        errors.append(validationError)
        if error.isEvaluationFailure {
          evaluationErrors.append(validationError)
          break
        }
      }
    }

    for keyword in unknownKeywords {
      annotations.insertUnknown(
        keyword: keyword,
        context: .init(
          location: self.location.appending(.key(keyword)),
          context: context,
          uri: baseURIForAbsoluteLocation(),
          locations: cache
        ),
        at: location,
        value: schemaValue[keyword]!
      )
    }

    let collectedAnnotations = annotations.allAnnotations()

    return ValidationResult(
      valid: errors.isEmpty,
      keywordLocation: self.location,
      absoluteKeywordLocation: context.preparesDecisionPlan
        ? preparedAbsoluteLocation
        : selfAbsoluteLocation(),
      instanceLocation: location,
      errors: errors.isEmpty ? nil : errors,
      evaluationErrors: evaluationErrors.isEmpty ? nil : evaluationErrors,
      annotations: collectedAnnotations.isEmpty ? nil : collectedAnnotations
    )
  }

  package func asSchema() -> Schema {
    .init(schema: self, location: location, context: context, documentURL: documentURL)
  }

  private func baseURIForAbsoluteLocation() -> URL {
    uri ?? documentURL
  }

  private func selfAbsoluteLocation() -> URL? {
    if let prepared = cache.frozenSelfLocation() { return prepared }
    if context.isFrozenDiagnosticEvaluation {
      return context.absoluteLocation(for: location, relativeTo: baseURIForAbsoluteLocation())
    }
    return cache.selfLocation {
      context.absoluteLocation(for: location, relativeTo: baseURIForAbsoluteLocation())
    }
  }

  private func absoluteKeywordLocation(for keywordName: String) -> URL? {
    if let prepared = cache.frozenKeywordLocation(named: keywordName) { return prepared }
    if context.isFrozenDiagnosticEvaluation {
      return absoluteKeywordLocation(forPointer: location.appending(.key(keywordName)))
    }
    return cache.errorLocation(named: keywordName) {
      absoluteKeywordLocation(forPointer: self.location.appending(.key(keywordName)))
    }
  }

  private func absoluteKeywordLocation(forPointer pointer: JSONPointer) -> URL? {
    context.absoluteLocation(for: pointer, relativeTo: baseURIForAbsoluteLocation())
  }
}
