import JSONSchema

/// Captures property names encountered during validation.
public struct CapturedPropertyNames<Name: Hashable> {
  /// Property names that were validated successfully, in encounter order.
  public var seen: [Name]
  /// The original string keys from the instance.
  public var raw: [String]

  public init(seen: [Name] = [], raw: [String] = []) {
    self.seen = seen
    self.raw = raw
  }
}

extension JSONComponents {
  /// A JSON schema component that augments a base schema with `propertyNames` support
  /// and captures property names that successfully validate.
  public struct PropertyNames<
    Base: JSONSchemaComponent,
    Names: JSONSchemaComponent
  >: JSONSchemaComponent where Names.Output: Hashable {
    public var schemaValue: SchemaValue

    var base: Base
    let propertyNamesSchema: Names

    public init(base: Base, propertyNamesSchema: Names) {
      self.base = base
      self.propertyNamesSchema = propertyNamesSchema
      schemaValue = base.schemaValue
      schemaValue[Keywords.PropertyNames.name] = propertyNamesSchema.schemaValue.value
    }

    public func parse(
      _ input: JSONValue
    ) -> Parsed<(Base.Output, CapturedPropertyNames<Names.Output>), ParseIssue> {
      ComponentParser.parse(input, with: self)
    }

    @_documentation(visibility: internal)
    public func output(
      of value: JSONValue,
      with parser: inout ComponentParser
    ) throws(ComponentFailure) -> (Base.Output, CapturedPropertyNames<Names.Output>) {
      guard parser.scope != nil else { return try parser.outputOfRoot(self, value: value) }
      guard case .object(let dict) = value else {
        throw parser.failure(.typeMismatch(expected: .object, actual: value))
      }

      let baseOutput = try? base.output(of: value, with: &parser)

      var seen: [Names.Output] = []
      var raw: [String] = []
      for key in dict.keys {
        let issueCount = parser.issues.count
        do throws(ComponentFailure) {
          let name = try parser.output(
            of: .string(key.rawValue),
            from: propertyNamesSchema,
            keyword: Keywords.PropertyNames.self,
            appliedTo: .key(key)
          )
          seen.append(name)
          raw.append(key.rawValue)
        } catch {
          parser.removeIssues(since: issueCount)
        }
      }

      guard let baseOutput else { throw ComponentFailure() }
      return (baseOutput, CapturedPropertyNames(seen: seen, raw: raw))
    }
  }
}

extension JSONSchemaComponent {
  /// Adds property name validation to the schema and captures any names that
  /// successfully validate.
  ///
  /// - Parameter content: A string schema component used to validate property names.
  /// - Returns: A new component that validates and captures property names.
  public func propertyNames<C: JSONSchemaComponent>(
    @JSONSchemaBuilder _ content: () -> C
  ) -> JSONComponents.PropertyNames<Self, C> where C.Output: Hashable {
    JSONComponents.PropertyNames(
      base: self,
      propertyNamesSchema: content()
    )
  }
}
