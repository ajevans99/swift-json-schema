import Foundation

protocol CoreKeyword: Keyword {}

extension CoreKeyword {
  package static var vocabulary: String {
    "https://json-schema.org/draft/2020-12/vocab/core"
  }
}

extension Keywords {
  /// https://json-schema.org/draft/2020-12/json-schema-core#name-the-id-keyword
  ///
  /// The schema object processes it, because it affects all other keywords.
  package final class Identifier: CoreKeyword {
    package static let name = "$id"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }
  }

  package final class Defs: CoreKeyword, SubschemaContainer {
    package static let name = "$defs"

    package let value: JSONValue
    package let context: KeywordContext

    /// The definitions that have been compiled so far.
    private let definitions = LockIsolated<[JSONKey: CompiledSchema]>([:])

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }

    /// Compiles definitions with identifiers, which have to be known before the first reference
    /// is resolved. All others are only compiled if a reference leads to them.
    package func register() {
      guard !context.isFreeOfIdentifiers, case .object(let members) = value else { return }
      for (name, definition) in members where definition.declaresIdentifiers {
        _ = compile(definition, named: name, isFreeOfIdentifiers: false)
      }
    }

    func subschema(at member: JSONPointer.Component?) -> Unmanaged<CompiledSchema>? {
      guard let name = member?.key else { return nil }
      if let definition = definitions.read({ $0[name] }) { return .passUnretained(definition) }
      guard let definition = value.object?[name] else { return nil }
      return compile(definition, named: name, isFreeOfIdentifiers: true)
        .map(Unmanaged.passUnretained)
    }

    /// Racing evaluations may each compile a definition. All of them use the first one.
    private func compile(
      _ definition: JSONValue,
      named name: JSONKey,
      isFreeOfIdentifiers: Bool
    ) -> CompiledSchema? {
      let schema = try? context.compileSeparately(
        definition,
        in: Self.name,
        at: .key(name),
        isFreeOfIdentifiers: isFreeOfIdentifiers
      )
      guard let schema else { return nil }
      return definitions.withLock { definitions in
        if let existing = definitions[name] { return existing }
        definitions[name] = schema
        return schema
      }
    }
  }

  package final class Anchor: CoreKeyword {
    package static let name = "$anchor"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }

    package func register() {
      guard let name = value.string else { return }
      context.registerAnchor(name)
    }
  }

  package final class DynamicAnchor: CoreKeyword {
    package static let name = "$dynamicAnchor"

    package let value: JSONValue
    package let context: KeywordContext

    package init(value: JSONValue, context: KeywordContext) {
      self.value = value
      self.context = context
    }

    package func register() {
      guard let name = value.string, context.registerAnchor(name) else { return }
      context.context.registerDynamicAnchor(
        name,
        at: context.position.pointer,
        baseURI: context.uri
      )
    }
  }
}

extension KeywordContext {
  /// Registers an anchor for the schema object, unless its name can't be part of a URL.
  @discardableResult
  fileprivate func registerAnchor(_ name: String) -> Bool {
    var components = URLComponents(url: uri, resolvingAgainstBaseURL: true)
    components?.fragment = name
    guard let url = components?.url else { return false }
    context.registerAnchor(url, named: name, at: position.pointer)
    return true
  }
}

extension JSONValue {
  /// Whether a schema may contain, at any depth, a keyword that references can find it by.
  fileprivate var declaresIdentifiers: Bool {
    switch self {
    case .object(let members):
      members.keys.contains {
        $0.rawValue.utf8.first == UInt8(ascii: "$")
          && ($0 == JSONKey(Keywords.Identifier.name) || $0 == JSONKey(Keywords.Anchor.name)
            || $0 == JSONKey(Keywords.DynamicAnchor.name))
      } || members.values.contains(where: \.declaresIdentifiers)
    case .array(let elements):
      elements.contains(where: \.declaresIdentifiers)
    default:
      false
    }
  }
}
