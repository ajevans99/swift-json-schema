import JSONSchema

public struct JSONBooleanSchema: JSONSchemaComponent {
  public var schemaValue: SchemaValue

  init(value: Bool) {
    self.schemaValue = .boolean(value)
  }

  public func schema() -> Schema {
    definition()
  }

  public func parse(_ value: JSONValue) -> Parsed<Bool, ParseIssue> {
    ComponentParser.parse(value, with: self)
  }

  @_documentation(visibility: internal)
  public func output(
    of value: JSONValue,
    with parser: inout ComponentParser
  ) throws(ComponentFailure) -> Bool {
    switch schemaValue {
    case .boolean(let allowed):
      guard allowed else {
        throw parser.failure(.typeMismatch(expected: .boolean, actual: value))
      }
      return true
    case .object:
      // The public schema can be replaced or annotated after initialization.
      // Reuse its enclosing evaluation when available, rather than the original literal.
      let matchingSchema: JSONValue
      do {
        matchingSchema =
          try SchemaDocumentScope.current?.resolvedSchema(schemaValue.value) ?? schemaValue.value
      } catch {
        throw parser.failure(
          .projectionFailure(reason: "document schema resolution failed: \(error)")
        )
      }
      let result: ValidationResult
      if let evaluation = parser.scope?.evaluation, let rootSchema = parser.scope?.rootSchema,
        evaluation.instance == value,
        evaluation.schema == matchingSchema
          || SchemaDocumentScope.current?
            .matchesReference(
              source: evaluation.schema,
              referenceSchema: schemaValue,
              rootSchema: rootSchema
            ) == true
      {
        result = evaluation.result
      } else if let context = parser.scope?.context {
        guard parser.scope?.allowsIndependentEvaluation == true,
          !ParsingScope.hasCustomVocabulary(schemaValue.value),
          !ParsingScope.containsReference(schemaValue.value)
        else {
          throw parser.failure(
            .projectionFailure(
              reason:
                "referenced or custom-vocabulary schemas require matching evaluation structure"
            )
          )
        }
        result = definition(context: context.independentContext()).validate(value)
      } else {
        result = definition().validate(value)
      }
      guard result.isValid else { throw parser.failure(.runtimeValidationIssue(result)) }
      return true
    }
  }
}

extension JSONBooleanSchema: ExpressibleByBooleanLiteral {
  public init(booleanLiteral value: BooleanLiteralType) {
    self.init(value: value)
  }
}
