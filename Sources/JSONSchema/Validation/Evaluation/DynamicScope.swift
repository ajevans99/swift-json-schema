import Foundation

/// The `$dynamicAnchor`s of one schema resource, by name.
final class ResourceAnchors: Sendable {
  struct Anchor: Sendable {
    let pointer: JSONPointer
    let baseURI: URL
  }

  private let anchors: [String: Anchor]

  init(_ anchors: [String: Anchor] = [:]) {
    self.anchors = anchors
  }

  subscript(name: String) -> Anchor? { anchors[name] }

  var names: Dictionary<String, Anchor>.Keys { anchors.keys }

  func adding(_ anchor: Anchor, named name: String) -> ResourceAnchors {
    ResourceAnchors(anchors.merging([name: anchor]) { existing, _ in existing })
  }
}

/// The resources that an evaluation has entered and that declare dynamic anchors, outermost first.
///
/// A resource is in scope from the first of its schemas that the evaluation enters. Entering it
/// again further in makes no difference, because the outermost anchor wins.
struct DynamicScope {
  private struct Resource {
    let context: Context
    let documentURL: URL
    let anchors: ResourceAnchors
  }

  private var resources: ContiguousArray<Resource> = []

  /// The context that ``anchorVersion`` belongs to.
  private var context: Context?
  /// Changes when anchors are added to the context, which compiling a schema can do.
  private var anchorVersion = 0

  var count: Int { resources.count }

  /// Takes note of anchors that were added to the context, after compiling a schema.
  mutating func refresh(_ context: Context) {
    self.context = context
    anchorVersion = context.dynamicAnchorVersion
  }

  /// Takes note of the anchors that were in the context at a known version.
  mutating func update(to version: Int, in context: Context) {
    if version > anchorVersion || self.context?.sharesStorage(with: context) != true {
      refresh(context)
    }
  }

  /// Enters the resource of a schema for the duration of its evaluation.
  @inline(__always)
  mutating func enterResource(of schema: ObjectSchema) {
    if context !== schema.context, context?.sharesStorage(with: schema.context) != true {
      refresh(schema.context)
    }
    // Few schemas use dynamic anchors at all.
    if anchorVersion > 0 { enterAnchoredResource(of: schema) }
  }

  private mutating func enterAnchoredResource(of schema: ObjectSchema) {
    guard let anchors = schema.resourceAnchors(version: anchorVersion),
      !resources.contains(where: { $0.anchors === anchors })
    else { return }
    resources.append(
      Resource(context: schema.context, documentURL: schema.documentURL, anchors: anchors)
    )
  }

  /// Leaves the resources entered since there were `count`.
  @inline(__always)
  mutating func leave(to count: Int) {
    if resources.count > count { resources.removeLast(resources.count - count) }
  }

  /// The outermost anchor with a name, and the document that it is in.
  func anchor(
    named name: String,
    in context: Context
  ) -> (document: URL, anchor: ResourceAnchors.Anchor)? {
    for resource in resources where resource.context.sharesStorage(with: context) {
      if let anchor = resource.anchors[name] { return (resource.documentURL, anchor) }
    }
    return nil
  }

  /// Whether the resources entered since there were `count` declare anchors with names that
  /// weren't in scope before.
  func hasNewAnchors(in context: Context, since count: Int) -> Bool {
    guard resources.count > count else { return false }
    let relevant = { (resource: Resource) in resource.context.sharesStorage(with: context) }
    let known = Set(resources[..<count].filter(relevant).flatMap(\.anchors.names))
    return resources[count...].filter(relevant).flatMap(\.anchors.names)
      .contains {
        !known.contains($0)
      }
  }
}
