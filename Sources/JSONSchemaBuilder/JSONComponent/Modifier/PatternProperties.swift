import JSONSchema

/// The result of validating `patternProperties` against an input object.
///
/// Keys are Swift Strings. If two matched names differ only in Unicode spelling (for example a
/// precomposed and a decomposed "é"), they can't both be stored, so parsing fails with
/// ``ParseIssue/keyConversionFailed(_:)`` instead of silently dropping one.
public struct PatternPropertiesParseResult<PatternOut> {
  public typealias MatchingKey = String

  public struct Match {
    /// The instance value for the match.
    public let value: PatternOut
    /// The regex that caused the match, from the schema.
    public let regex: String
  }

  /// The key is the instance string that matches the regex.
  public let matches: [MatchingKey: Match]
}

extension JSONComponents {
  /// A JSON schema component that augments a base schema with patternProperties support.
  /// Each key in the input object is tested against the provided regex patterns,
  /// and matched values are validated using the associated subschemas.
  public struct PatternProperties<
    Base: JSONSchemaComponent,
    PatternProps: PropertyCollection
  >: JSONSchemaComponent {
    public var schemaValue: SchemaValue

    var base: Base
    let patternPropertiesSchema: PatternProps

    public init(base: Base, patternPropertiesSchema: PatternProps) {
      self.base = base
      self.patternPropertiesSchema = patternPropertiesSchema
      schemaValue = base.schemaValue
      schemaValue[Keywords.PatternProperties.name] = patternPropertiesSchema.schemaValue.value
    }

    public func parse(
      _ input: JSONValue
    ) -> Parsed<(Base.Output, PatternPropertiesParseResult<PatternProps.Output>), ParseIssue> {
      guard ParsingScope.current == nil else { return parseProperties(input) }
      return ParsingScope.withRoot(self, value: input) { parseProperties(input) }
    }

    private func parseProperties(
      _ input: JSONValue
    ) -> Parsed<(Base.Output, PatternPropertiesParseResult<PatternProps.Output>), ParseIssue> {
      guard case .object(let dict) = input else {
        return .error(.typeMismatch(expected: .object, actual: input))
      }

      let baseResult = base.parse(input)

      var matches = [JSONKey: PatternPropertiesParseResult<PatternProps.Output>.Match]()
      for (patternString, _) in patternPropertiesSchema.schemaValue.object ?? [:] {
        let pattern: SchemaPattern
        do {
          pattern = try SchemaPattern(patternString.rawValue)
        } catch {
          return .error(
            .invalidRegularExpression(
              pattern: patternString.rawValue,
              reason: String(describing: error)
            )
          )
        }
        for (key, value) in dict where pattern.matches(key.rawValue) {
          let singleKeyDict = [patternString: value]
          let parsed = ParsingScope.$propertyLocation.withValue(
            .init(keyword: Keywords.PatternProperties.name, instanceKey: key)
          ) {
            patternPropertiesSchema.validate(singleKeyDict)
          }
          switch parsed {
          case .valid(let out):
            matches[key] = .init(value: out, regex: patternString.rawValue)
          case .invalid:
            continue
          }
        }
      }

      switch baseResult {
      case .valid(let baseOut):
        var stringKeyed = [String: PatternPropertiesParseResult<PatternProps.Output>.Match]()
        stringKeyed.reserveCapacity(matches.count)
        for key in dict.keys where !matches.isEmpty {
          guard let match = matches[key] else { continue }
          if stringKeyed.updateValue(match, forKey: key.rawValue) != nil,
            let first = dict.keys.first(where: { $0.rawValue == key.rawValue })
          {
            return .error(.keyConversionFailed(.canonicalCollision(first: first, second: key)))
          }
        }
        return .valid((baseOut, .init(matches: stringKeyed)))
      case .invalid(let errs):
        return .invalid(errs)
      }
    }
  }
}
