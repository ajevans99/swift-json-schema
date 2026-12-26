import JSONSchema

/// Where in a document a parser is.
///
/// Only compositions, references and a few other components need to know how the schema of the
/// document was evaluated. So parsers just keep track of the way to each component, and evaluations
/// are looked up when a component asks for one.
struct ParsingScope: Sendable {
  /// Where components outside of the library are called from. All others know that from the parser.
  @TaskLocal static var current: ParsingScope?

  /// A schema on the way, and the part of the document that it applies to.
  private struct Step: Sendable {
    enum Origin: Sendable {
      case root(definition: JSONValue)
      /// The schema is in the value of a keyword. It may apply to a part of the instance.
      case keyword(any Keyword.Type, member: JSONPointer.Component?, part: JSONPointer.Component?)
      case branch
      case reference
    }

    let origin: Origin
    let instance: JSONValue
    /// The evaluation of the schema, once it has been looked up. There is none if the component
    /// doesn't match the schema around it.
    var evaluation: SchemaEvaluation??
  }

  /// Where the schemas of properties are, if they aren't in the value of `properties`.
  struct PropertyLocation: Sendable {
    let keyword: any Keyword.Type
    let instanceKey: JSONKey
  }

  private var steps: ContiguousArray<Step>
  private var matches = SchemaMatches()
  /// The schema that references lead into, if it isn't the one that the root step evaluated.
  private let enclosingSchema: JSONValue?
  private(set) var propertyLocation: PropertyLocation?

  /// Creates the scope of a document that hasn't been evaluated.
  init(definition: JSONValue, instance: JSONValue) {
    steps = [Step(origin: .root(definition: definition), instance: instance, evaluation: nil)]
    enclosingSchema = nil
  }

  /// Creates the scope of a document, or of a schema inside of it.
  init(evaluation: SchemaEvaluation, enclosingSchema: JSONValue? = nil) {
    steps = [
      Step(origin: .branch, instance: evaluation.instance, evaluation: .some(evaluation))
    ]
    self.enclosingSchema = enclosingSchema
  }

  // MARK: - Moving

  /// Where to return to after parsing something inside.
  struct Mark {
    fileprivate let count: Int
    fileprivate let propertyLocation: PropertyLocation?
  }

  /// Enters a schema in the value of a keyword.
  @inline(__always)
  mutating func enter(
    keyword: any Keyword.Type,
    at member: JSONPointer.Component?,
    appliedTo part: JSONPointer.Component?,
    instance: JSONValue
  ) -> Mark {
    enter(
      Step(
        origin: .keyword(keyword, member: member, part: part),
        instance: instance,
        evaluation: nil
      )
    )
  }

  /// Enters the schema that a reference leads to, unless the reference didn't match its schema.
  mutating func enterTarget(_ evaluation: SchemaEvaluation?, instance: JSONValue) -> Mark {
    enter(Step(origin: .reference, instance: instance, evaluation: .some(evaluation)))
  }

  mutating func enterBranch(_ evaluation: SchemaEvaluation, instance: JSONValue) -> Mark {
    enter(Step(origin: .branch, instance: instance, evaluation: .some(evaluation)))
  }

  /// Stays in the same schema, for properties whose schemas are in the value of another keyword.
  mutating func enterProperties(at location: PropertyLocation) -> Mark {
    let mark = Mark(count: steps.count, propertyLocation: propertyLocation)
    propertyLocation = location
    return mark
  }

  @inline(__always)
  private mutating func enter(_ step: Step) -> Mark {
    let mark = Mark(count: steps.count, propertyLocation: propertyLocation)
    steps.append(step)
    propertyLocation = nil
    return mark
  }

  @inline(__always)
  mutating func leave(to mark: Mark) {
    // Removing several at once takes much longer, even if there is only one.
    while steps.count > mark.count { steps.removeLast() }
    propertyLocation = mark.propertyLocation
  }

  // MARK: - Evaluations

  /// The evaluation of the schema that the parser is in.
  var evaluation: SchemaEvaluation? {
    mutating get { evaluation(at: steps.count - 1) }
  }

  private mutating func evaluation(at index: Int) -> SchemaEvaluation? {
    var known = index
    while known > 0, steps[known].evaluation == nil { known -= 1 }
    var evaluation: SchemaEvaluation?
    for index in known ... index {
      if let found = steps[index].evaluation {
        evaluation = found
        continue
      }
      let instance = steps[index].instance
      switch steps[index].origin {
      case .root(let definition):
        evaluation = DefinitionCache.evaluate(instance, with: definition)
      case .keyword(let keyword, let member, let part):
        evaluation = evaluation?.child(of: keyword, at: member, appliedTo: part, instance: instance)
      case .branch, .reference:
        preconditionFailure("These always have an evaluation")
      }
      steps[index].evaluation = .some(evaluation)
    }
    return evaluation
  }

  /// The evaluation of the schema that the parser is in, if that is equal to another one.
  mutating func evaluation(of schema: JSONValue) -> SchemaEvaluation? {
    guard let evaluation, evaluation.hasSchema(schema, comparedBefore: &matches) else { return nil }
    return evaluation
  }

  /// The evaluation of a branch of a composition with its outcome, if its schema is equal to
  /// another one.
  mutating func branchEvaluation(
    of schema: JSONValue,
    keyword: any Keyword.Type,
    index: Int?,
    instance: JSONValue
  ) -> SchemaEvaluation? {
    guard
      let branch = evaluation?
        .child(of: keyword, at: index.map(JSONPointer.Component.index), instance: instance),
      branch.hasSchema(schema, comparedBefore: &matches)
    else { return nil }
    return branch.decided
  }

  /// The evaluation of the whole document.
  private var rootEvaluation: SchemaEvaluation {
    mutating get { evaluation(at: 0).unsafelyUnwrapped }
  }

  var context: Context {
    mutating get { rootEvaluation.context }
  }

  var rootSchema: JSONValue {
    mutating get { enclosingSchema ?? rootEvaluation.schema }
  }

  /// Whether a schema that doesn't refer to anything around it means the same on its own.
  var allowsIndependentEvaluation: Bool {
    mutating get {
      // Looking through the root schema and the targets of references covers everything in between.
      let root = rootEvaluation
      if Self.hasCustomVocabulary(root.schema) { return false }
      return steps.dropFirst()
        .allSatisfy { step in
          guard case .reference = step.origin else { return true }
          guard case .some(.some(let target)) = step.evaluation else { return false }
          return enclosingSchema == nil && root.isInSameDocument(as: target)
            || !Self.hasCustomVocabulary(target.schema)
        }
    }
  }

  // MARK: - Schemas

  static func hasCustomVocabulary(_ value: JSONValue) -> Bool {
    containsScopeKeyword(value) { keyword, value in
      keyword == "$vocabulary"
        || (keyword == "$schema" && value != .string(Dialect.draft2020_12.rawValue))
    }
  }

  static func containsReference(_ value: JSONValue) -> Bool {
    containsScopeKeyword(value) { keyword, _ in
      keyword == "$ref" || keyword == "$dynamicRef"
    }
  }

  private static func containsScopeKeyword(
    _ value: JSONValue,
    matching predicate: (String, JSONValue) -> Bool
  ) -> Bool {
    switch value {
    case .object(let object):
      if object.contains(where: { predicate($0.key.rawValue, $0.value) }) { return true }
      return object.contains { keyword, value in
        switch keyword {
        case "$recursiveRef", "$recursiveAnchor":
          return false
        case "$defs", "definitions", "properties", "patternProperties", "dependentSchemas",
          "dependencies":
          // Map entry names are not keywords, even when named $recursiveRef or $recursiveAnchor.
          if let entries = value.object {
            return entries.values.contains { containsScopeKeyword($0, matching: predicate) }
          }
        case "allOf", "anyOf", "oneOf", "prefixItems":
          return value.array?.contains { containsScopeKeyword($0, matching: predicate) } ?? false
        case "additionalProperties", "unevaluatedProperties", "items", "unevaluatedItems",
          "contains", "propertyNames", "not", "if", "then", "else", "contentSchema":
          return containsScopeKeyword(value, matching: predicate)
        default: break
        }
        // Instance data in const, enum, defaults, examples and extensions is not a schema.
        return false
      }
    case .array(let values):
      return values.contains { containsScopeKeyword($0, matching: predicate) }
    default: return false
    }
  }
}
