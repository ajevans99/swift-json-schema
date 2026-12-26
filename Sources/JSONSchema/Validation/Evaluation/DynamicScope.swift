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

  /// Where an evaluation is, to return to after evaluating a subschema.
  ///
  /// Schemas outlive evaluations, which don't have to retain them or what they refer to.
  struct Mark {
    fileprivate let count: Int
    fileprivate unowned(unsafe) let context: Context?
    fileprivate unowned(unsafe) let resource: SchemaResource?
    fileprivate let resourceVersion: Int
  }

  private var resources: ContiguousArray<Resource> = []

  /// The context that ``anchorVersion`` belongs to.
  private unowned(unsafe) var context: Context?
  /// Changes when anchors are added to the context, which compiling a schema can do.
  private var anchorVersion = 0

  /// The resource of the schema that is being evaluated, and the version of its anchors that is
  /// in scope.
  private unowned(unsafe) var resource: SchemaResource?
  private var resourceVersion = 0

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

  /// Enters a schema until ``leave(to:)`` is called with the result.
  @inline(__always)
  mutating func enter(_ schema: ObjectSchema) -> Mark {
    let mark = Mark(
      count: resources.count,
      context: context,
      resource: resource,
      resourceVersion: resourceVersion
    )
    // Most schemas are in the same resource as the ones around them.
    if schema.resource !== resource || resourceVersion != anchorVersion { move(to: schema) }
    return mark
  }

  @inline(__always)
  mutating func leave(to mark: Mark) {
    if resources.count > mark.count { resources.removeLast(resources.count - mark.count) }
    if let context = mark.context, context !== self.context { refresh(context) }
    resource = mark.resource
    resourceVersion = mark.resourceVersion
  }

  private mutating func move(to schema: ObjectSchema) {
    if context?.sharesStorage(with: schema.context) != true { refresh(schema.context) }
    resource = schema.resource
    resourceVersion = anchorVersion

    // Few schemas use dynamic anchors at all.
    guard anchorVersion > 0,
      let anchors = schema.resource.anchors(in: schema.context, version: anchorVersion),
      !resources.contains(where: { $0.anchors === anchors })
    else { return }
    resources.append(
      Resource(context: schema.context, documentURL: schema.documentURL, anchors: anchors)
    )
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
