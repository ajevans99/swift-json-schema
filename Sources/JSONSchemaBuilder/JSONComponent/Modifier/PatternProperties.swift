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
      ComponentParser.parse(input, with: self)
    }

    @_documentation(visibility: internal)
    public func output(
      of value: JSONValue,
      with parser: inout ComponentParser
    ) throws(ComponentFailure) -> (Base.Output, PatternPropertiesParseResult<PatternProps.Output>) {
      guard parser.scope != nil else { return try parser.outputOfRoot(self, value: value) }
      guard case .object(let dict) = value else {
        throw parser.failure(.typeMismatch(expected: .object, actual: value))
      }

      let issueCount = parser.issues.count
      let baseOutput = try? base.output(of: value, with: &parser)

      var matches = [JSONKey: PatternPropertiesParseResult<PatternProps.Output>.Match]()
      for (patternString, _) in patternPropertiesSchema.schemaValue.object ?? [:] {
        let pattern: SchemaPattern
        do {
          pattern = try SchemaPattern(patternString.rawValue)
        } catch {
          parser.removeIssues(since: issueCount)
          throw parser.failure(
            .invalidRegularExpression(
              pattern: patternString.rawValue,
              reason: String(describing: error)
            )
          )
        }
        for (key, value) in dict where pattern.matches(key.rawValue) {
          var input = PropertyInput([patternString: value] as JSONValue.Object)
          let matchIssueCount = parser.issues.count
          let mark = parser.scope?
            .enterProperties(
              at: .init(keyword: Keywords.PatternProperties.self, instanceKey: key)
            )
          defer { if let mark { parser.scope?.leave(to: mark) } }
          do throws(ComponentFailure) {
            let output = try patternPropertiesSchema.output(from: &input, with: &parser)
            matches[key] = .init(value: output, regex: patternString.rawValue)
          } catch {
            parser.removeIssues(since: matchIssueCount)
          }
        }
      }

      guard let baseOutput else { throw ComponentFailure() }
      var stringKeyed = [String: PatternPropertiesParseResult<PatternProps.Output>.Match]()
      stringKeyed.reserveCapacity(matches.count)
      for key in dict.keys where !matches.isEmpty {
        guard let match = matches[key] else { continue }
        if stringKeyed.updateValue(match, forKey: key.rawValue) != nil,
          let first = dict.keys.first(where: { $0.rawValue == key.rawValue })
        {
          throw parser.failure(
            .keyConversionFailed(.canonicalCollision(first: first, second: key))
          )
        }
      }
      return (baseOutput, .init(matches: stringKeyed))
    }
  }
}
