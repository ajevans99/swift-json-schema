import JSONSchema

extension JSONPropertyComponents {
  public struct PropertyArray<Component: PropertyCollection>: PropertyCollection {
    let components: [Component]

    public var requiredKeys: [String] {
      components.flatMap(\.requiredKeys)
    }

    public var schemaValue: SchemaValue {
      components.reduce(into: SchemaValue.object([:])) { result, component in
        result.merge(component.schemaValue)
      }
    }

    public func validate(
      _ dictionary: [JSONKey: JSONValue]
    ) -> Parsed<[Component.Output], ParseIssue> {
      ComponentParser.parse(dictionary, with: self)
    }

    @_documentation(visibility: internal)
    public func output(
      from input: inout PropertyInput,
      with parser: inout ComponentParser
    ) throws(ComponentFailure) -> [Component.Output] {
      var outputs: [Component.Output] = []
      let issueCount = parser.issues.count
      for component in components {
        do throws(ComponentFailure) {
          outputs.append(try component.output(from: &input, with: &parser))
        } catch {
          // The components after it may have issues too.
        }
      }
      guard parser.issues.count == issueCount else { throw ComponentFailure() }
      return outputs
    }
  }
}
