import JSONSchema

/// The result of validating additionalProperties against an input object.
/// Stores all extra key-value pairs that were not handled by the base schema.
///
/// Keys are Swift Strings. If two extra names differ only in Unicode spelling (for example a
/// precomposed and a decomposed "é"), they can't both be stored, so parsing fails with
/// ``ParseIssue/keyConversionFailed(_:)`` instead of silently dropping one.
public struct AdditionalPropertiesParseResult<AdditionalOut> {
  public let matches: [String: AdditionalOut]
}

extension JSONComponents {
  /// A JSON schema component that augments a base schema with additionalProperties support.
  /// Properties not declared by `properties` or matched by `patternProperties` are parsed
  /// using the additional schema. Parsing failures are reported rather than dropping entries.
  public struct AdditionalProperties<
    Base: JSONSchemaComponent,
    AdditionalProps: JSONSchemaComponent
  >: JSONSchemaComponent {
    public var schemaValue: SchemaValue

    var base: Base
    let additionalPropertiesSchema: AdditionalProps

    public init(base: Base, additionalProperties: AdditionalProps) {
      self.base = base
      self.additionalPropertiesSchema = additionalProperties
      schemaValue = base.schemaValue
      schemaValue[Keywords.AdditionalProperties.name] = additionalProperties.schemaValue.value
    }

    public func parse(
      _ input: JSONValue
    ) -> Parsed<(Base.Output, AdditionalPropertiesParseResult<AdditionalProps.Output>), ParseIssue>
    {
      ComponentParser.parse(input, with: self)
    }

    @_documentation(visibility: internal)
    public func output(
      of value: JSONValue,
      with parser: inout ComponentParser
    ) throws(ComponentFailure)
      -> (Base.Output, AdditionalPropertiesParseResult<AdditionalProps.Output>)
    {
      guard parser.scope != nil else { return try parser.outputOfRoot(self, value: value) }
      guard case .object(let dictionary) = value else {
        throw parser.failure(.typeMismatch(expected: .object, actual: value))
      }

      let issueCount = parser.issues.count
      let baseOutput = try? base.output(of: value, with: &parser)
      let enclosingSchema = parser.scope?.evaluation?.schema.object
      let declaredProperties =
        enclosingSchema?[Keywords.Properties.name]?.object
        ?? schemaValue[Keywords.Properties.name]?.object ?? [:]
      let patternProperties =
        enclosingSchema?[Keywords.PatternProperties.name]?.object
        ?? schemaValue[Keywords.PatternProperties.name]?.object ?? [:]
      var patterns: [SchemaPattern] = []
      for pattern in patternProperties.keys {
        do {
          patterns.append(try SchemaPattern(pattern.rawValue))
        } catch {
          parser.removeIssues(since: issueCount)
          throw parser.failure(
            .invalidRegularExpression(pattern: pattern.rawValue, reason: String(describing: error))
          )
        }
      }

      var additionalProperties: [String: AdditionalProps.Output] = [:]
      var hasAdditionalFailure = false
      var collision: JSONKeyConversionError?
      for (key, value) in dictionary
      where declaredProperties[key] == nil
        && !patterns.contains(where: { $0.matches(key.rawValue) })
      {
        do throws(ComponentFailure) {
          let output = try parser.output(
            of: value,
            from: additionalPropertiesSchema,
            keyword: Keywords.AdditionalProperties.self,
            appliedTo: .key(key)
          )
          if additionalProperties.updateValue(output, forKey: key.rawValue) != nil,
            collision == nil,
            let first = dictionary.keys.first(where: { $0.rawValue == key.rawValue })
          {
            collision = .canonicalCollision(first: first, second: key)
          }
        } catch {
          hasAdditionalFailure = true
        }
      }

      guard let baseOutput, !hasAdditionalFailure else { throw ComponentFailure() }
      if let collision { throw parser.failure(.keyConversionFailed(collision)) }
      return (baseOutput, .init(matches: additionalProperties))
    }
  }
}
