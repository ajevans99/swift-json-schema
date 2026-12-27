import Foundation

/// Looks at all references of a document without following them.
struct ReferenceSurvey {
  let document: JSONValue
  let resource: SchemaResource
  let context: Context
  private var anchors: Set<String> = []

  init(document: JSONValue, resource: SchemaResource, context: Context) {
    self.document = document
    self.resource = resource
    self.context = context
  }

  /// Whether every reference leads to a place inside of the document that is already known. Then
  /// following one doesn't change the context, and nothing else can change where it leads.
  mutating func isSelfContained() -> Bool { isSelfContained(document, isRoot: true) }

  private mutating func isSelfContained(_ value: JSONValue, isRoot: Bool = false) -> Bool {
    switch value {
    case .object(let members):
      members.allSatisfy { name, value in
        guard case .string(let string) = value else { return isSelfContained(value) }
        return switch name.rawValue {
        // References inside of another resource are relative to that.
        case Keywords.Identifier.name: isRoot
        // If several have the same name, there is no telling which of them is known.
        case Keywords.Anchor.name, Keywords.DynamicAnchor.name:
          anchors.insert(string).inserted && isKnownAnchor(string)
        case Keywords.Reference.name, Keywords.DynamicReference.name: isKnownPlace(string)
        default: true
        }
      }
    case .array(let elements): elements.allSatisfy { isSelfContained($0) }
    default: true
    }
  }

  private func isKnownPlace(_ reference: String) -> Bool {
    if reference.isPlainPointerFragment {
      return switch document.value(at: JSONPointer(from: reference)) {
      case .object, .boolean: true
      default: false
      }
    }
    return reference.isPlainNameFragment && isKnownAnchor(String(reference.dropFirst()))
  }

  /// Anchors are only known once the schema that they are in has been compiled, which doesn't
  /// happen along with the document if no keyword refers to it.
  private func isKnownAnchor(_ name: String) -> Bool {
    resource.location(ofAnchor: name).map { context.anchors[$0] != nil } ?? false
  }
}
