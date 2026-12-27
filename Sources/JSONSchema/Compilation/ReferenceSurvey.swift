import Foundation

/// Looks at all references of a document without following them.
struct ReferenceSurvey {
  let document: JSONValue
  let resource: SchemaResource
  let context: Context

  /// Whether every reference leads to a place inside of the document that is already known. Then
  /// following one doesn't change the context, and nothing else can change where it leads.
  var isSelfContained: Bool { isSelfContained(document, isRoot: true) }

  private func isSelfContained(_ value: JSONValue, isRoot: Bool = false) -> Bool {
    switch value {
    case .object(let members):
      members.allSatisfy { name, value in
        guard case .string(let string) = value else { return isSelfContained(value) }
        return switch name.rawValue {
        // References inside of another resource are relative to that.
        case Keywords.Identifier.name: isRoot
        case Keywords.Anchor.name: isKnownAnchor(string)
        case Keywords.DynamicAnchor.name: isKnownAnchor(string) && isKnownDynamicAnchor(string)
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
  /// happen along with the document if no keyword refers to it. If several have the same name,
  /// even in another document with the same URL, the first one stays the only one.
  private func isKnownAnchor(_ name: String) -> Bool {
    resource.location(ofAnchor: name).map { context.anchors[$0] != nil } ?? false
  }

  /// Dynamic anchors are kept separately, so the first one can come after another anchor.
  private func isKnownDynamicAnchor(_ name: String) -> Bool {
    context.dynamicAnchors(of: resource.url).anchors?[name, version: .max] != nil
  }
}
