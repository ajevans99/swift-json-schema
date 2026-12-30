import Foundation
import OrderedCollections

extension Keywords {
  /// Keywords whose draft 7 meaning differs from, or was removed in, draft 2020-12.
  package enum Draft7 {}
}

extension Keywords.Draft7 {
  /// https://json-schema.org/draft-07/draft-handrews-json-schema-01#rfc.section.8.2
  ///
  /// Unlike draft 2020-12, a fragment declares a plain-name anchor, so `"#foo"` only names its
  /// schema and keeps the parent's base URI.
  package struct Identifier: IdentifierKeyword {
    package static let name = "$id"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }

    func processIdentifier() {}

    func processSubschema(baseURI: URL) -> URL? {
      guard let string = value.string,
        let url = URL(string: string, relativeTo: baseURI)?.absoluteURL
      else { return nil }

      let pointer = context.location.dropLast()
      var resource: URL?
      if !string.hasPrefix("#") {
        let resourceURL = url.withoutFragment ?? url
        let documentURL = context.uri.withoutFragment ?? context.uri
        context.context.registerIdentifier(
          resourceURL,
          location: .init(document: documentURL, pointer: pointer, dialect: context.context.dialect)
        )
        resource = resourceURL
      }

      if let fragment = url.fragment, !fragment.isEmpty,
        var components = URLComponents(url: resource ?? baseURI, resolvingAgainstBaseURL: true)
      {
        components.fragment = fragment
        if let anchorURL = components.url {
          context.context.registerAnchor(anchorURL, at: pointer)
        }
      }
      return resource
    }
  }

  /// https://json-schema.org/draft-07/draft-handrews-json-schema-validation-01#rfc.section.9
  package struct Definitions: IdentifierKeyword {
    package static let name = "definitions"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }

    func processIdentifier() { registerDefinitions() }
  }

  /// Not a draft 7 keyword, but many draft 7 schemas reference `#/$defs/...`. Reserving the name
  /// keeps those targets when a schema is encoded or decoded.
  package struct Defs: ReservedKeyword {
    package static let name = "$defs"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }
  }

  /// https://json-schema.org/draft-07/draft-handrews-json-schema-validation-01#rfc.section.6.4.1
  ///
  /// A schema value applies to every item; an array value applies its schemas by position and
  /// leaves the remaining items to `additionalItems`.
  package struct Items: ApplicatorKeyword {
    package static let name = "items"

    package let value: JSONValue
    package let context: KeywordContext

    private enum Subschemas: Sendable {
      case every(Schema)
      case positional([Schema])
    }

    private let subschemas: Subschemas

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      if let array = value.array {
        self.subschemas = .positional(array.extractSubschemas(using: context))
      } else {
        self.subschemas = .every(value.extractSubschema(using: context))
      }
    }

    package typealias AnnotationValue = Keywords.PrefixItems.AnnotationValue

    package func validate(
      _ input: JSONValue,
      at instanceLocation: JSONPointer,
      using annotations: inout AnnotationContainer
    ) throws(ValidationIssue) {
      guard let instances = input.array, !instances.isEmpty else { return }

      var builder = ValidationResultBuilder(keyword: self, instanceLocation: instanceLocation)
      let annotation: AnnotationValue
      switch subschemas {
      case .every(let schema):
        for (index, instance) in instances.enumerated() {
          try validate(
            instance,
            at: index,
            of: instanceLocation,
            against: schema,
            &builder,
            &annotations
          )
        }
        annotation = .everyIndex
      case .positional(let schemas):
        guard !schemas.isEmpty else { return }
        for (index, (instance, schema)) in zip(instances, schemas).enumerated() {
          try validate(
            instance,
            at: index,
            of: instanceLocation,
            against: schema,
            &builder,
            &annotations
          )
        }
        annotation =
          schemas.count >= instances.count ? .everyIndex : .largestIndex(schemas.count - 1)
      }

      // Record coverage even when an item fails, so `additionalItems` still validates the rest.
      annotations.insert(keyword: self, at: instanceLocation, value: annotation)
      try builder.throwIfErrors()
    }
  }

  /// https://json-schema.org/draft-07/draft-handrews-json-schema-validation-01#rfc.section.6.4.2
  ///
  /// Applies only to items after those matched by an array-valued sibling `items`.
  package struct AdditionalItems: ApplicatorKeyword {
    package static let name = "additionalItems"

    package let value: JSONValue
    package let context: KeywordContext

    private let subschema: Schema

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.subschema = value.extractSubschema(using: context)
    }

    package typealias AnnotationValue = Bool

    package func validate(
      _ input: JSONValue,
      at instanceLocation: JSONPointer,
      using annotations: inout AnnotationContainer
    ) throws(ValidationIssue) {
      guard let instances = input.array,
        case .largestIndex(let lastPositional)? = annotations.annotation(
          for: Items.self,
          at: instanceLocation,
          adjacentTo: context
        )?
        .value
      else { return }

      var builder = ValidationResultBuilder(keyword: self, instanceLocation: instanceLocation)
      for index in instances.indices.dropFirst(lastPositional + 1) {
        try validate(
          instances[index],
          at: index,
          of: instanceLocation,
          against: subschema,
          &builder,
          &annotations
        )
      }

      try builder.throwIfErrors()
      annotations.insert(keyword: self, at: instanceLocation, value: true)
    }
  }

  /// https://json-schema.org/draft-07/draft-handrews-json-schema-validation-01#rfc.section.6.5.7
  ///
  /// Draft 2020-12 splits this keyword into `dependentRequired` and `dependentSchemas`.
  package struct Dependencies: ApplicatorKeyword {
    package static let name = "dependencies"

    package let value: JSONValue
    package let context: KeywordContext

    private enum Dependency: Sendable {
      case properties([JSONKey])
      case schema(Schema)
    }

    private let dependencies: OrderedDictionary<JSONKey, Dependency>

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
      self.dependencies = OrderedDictionary(
        uniqueKeysWithValues: value.object?
          .compactMap { (key, rawValue) -> (JSONKey, Dependency)? in
            if let array = rawValue.array {
              return (key, .properties(array.compactMap { $0.string.map(JSONKey.init(_:)) }))
            }
            guard
              let schema = try? Schema(
                rawSchema: rawValue,
                location: context.location.appending(.key(key)),
                context: context.context,
                baseURI: context.uri
              )
            else { return nil }
            return (key, .schema(schema))
          } ?? []
      )
    }

    package typealias AnnotationValue = Never

    package func validate(
      _ input: JSONValue,
      at instanceLocation: JSONPointer,
      using annotations: inout AnnotationContainer
    ) throws(ValidationIssue) {
      guard let object = input.object else { return }

      var missing: [ValidationIssue] = []
      var builder = ValidationResultBuilder(keyword: self, instanceLocation: instanceLocation)
      for (key, dependency) in dependencies where object.keys.contains(key) {
        switch dependency {
        case .properties(let names):
          for name in names where !object.keys.contains(name) {
            missing.append(
              .missingDependentProperty(key: name.rawValue, dependentOn: key.rawValue)
            )
          }
        case .schema(let schema):
          var subAnnotations = AnnotationContainer()
          let result =
            try schema.validate(input, at: instanceLocation, annotations: &subAnnotations)
            .requiringComplete()
          builder.merging(result)
          if result.isValid { annotations.merge(subAnnotations) }
        }
      }

      let schemaErrors = builder.collectedErrors
      guard !schemaErrors.isEmpty else {
        return try throwMissingProperties(missing, at: instanceLocation)
      }
      throw .keywordFailure(
        keyword: Self.name,
        errors: missingPropertyErrors(missing, at: instanceLocation) + schemaErrors
      )
    }
  }
}

extension ApplicatorKeyword {
  fileprivate func validate(
    _ item: JSONValue,
    at index: Int,
    of instanceLocation: JSONPointer,
    against schema: Schema,
    _ builder: inout ValidationResultBuilder,
    _ annotations: inout AnnotationContainer
  ) throws(ValidationIssue) {
    var subAnnotations = AnnotationContainer()
    let result =
      try schema
      .validate(item, at: instanceLocation.appending(.index(index)), annotations: &subAnnotations)
      .requiringComplete()
    builder.merging(result)
    if result.isValid { annotations.merge(subAnnotations) }
  }
}

extension Keywords.Draft7.Items {
  package var diagnosticChildren: [Schema] {
    switch subschemas {
    case .every(let schema): [schema]
    case .positional(let schemas): schemas
    }
  }
}

extension Keywords.Draft7.AdditionalItems {
  package var diagnosticChildren: [Schema] { [subschema] }
}

extension Keywords.Draft7.Dependencies {
  package var diagnosticChildren: [Schema] {
    dependencies.values.compactMap {
      if case .schema(let schema) = $0 { return schema }
      return nil
    }
  }
}

extension Keywords.Draft7.Items {
  func everyDecisionPlan(_ prepare: (Schema) -> DecisionPlan?) -> DecisionPlan? {
    guard case .every(let schema) = subschemas, schema.rawSchema == value else { return nil }
    return prepare(schema)
  }

  func positionalDecisionPlans(_ prepare: (Schema) -> DecisionPlan?) -> [DecisionPlan]? {
    guard case .positional(let schemas) = subschemas,
      let values = value.array, schemas.count == values.count
    else { return nil }
    var result: [DecisionPlan] = []
    for (schema, raw) in zip(schemas, values) {
      guard schema.rawSchema == raw, let plan = prepare(schema) else { return nil }
      result.append(plan)
    }
    return result
  }
}

extension Keywords.Draft7.AdditionalItems {
  func decisionPlan(_ prepare: (Schema) -> DecisionPlan?) -> DecisionPlan? {
    subschema.rawSchema == value ? prepare(subschema) : nil
  }
}

extension Keywords.Draft7.Dependencies {
  func decisionPlans(
    _ prepare: (Schema) -> DecisionPlan?
  ) -> (
    required: [JSONKey: [JSONKey]], schemas: [JSONKey: DecisionPlan]
  )? {
    guard let object = value.object, object.count == dependencies.count else { return nil }
    var required: [JSONKey: [JSONKey]] = [:]
    var schemas: [JSONKey: DecisionPlan] = [:]
    for (key, dependency) in dependencies {
      switch dependency {
      case .properties(let names):
        guard object[key]?.array?.count == names.count else { return nil }
        required[key] = names
      case .schema(let schema):
        guard schema.rawSchema == object[key], let plan = prepare(schema) else { return nil }
        schemas[key] = plan
      }
    }
    return (required, schemas)
  }
}
