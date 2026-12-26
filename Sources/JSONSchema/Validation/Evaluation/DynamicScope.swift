import Foundation

/// A `$dynamicAnchor`.
final class ResourceAnchor: Sendable {
  let pointer: JSONPointer
  let baseURI: URL

  init(pointer: JSONPointer, baseURI: URL) {
    self.pointer = pointer
    self.baseURI = baseURI
  }
}

/// The `$dynamicAnchor`s of one schema resource, by name.
final class ResourceAnchors: Sendable {
  private let anchors: [String: ResourceAnchor]

  init(_ anchors: [String: ResourceAnchor] = [:]) {
    self.anchors = anchors
  }

  subscript(name: String) -> ResourceAnchor? { anchors[name] }

  var names: Dictionary<String, ResourceAnchor>.Keys { anchors.keys }

  func adding(_ anchor: ResourceAnchor, named name: String) -> ResourceAnchors {
    ResourceAnchors(anchors.merging([name: anchor]) { existing, _ in existing })
  }
}

/// The resources that an evaluation has entered and that declare dynamic anchors, outermost first.
///
/// A resource is in scope from the first of its schemas that the evaluation enters. Entering it
/// again further in makes no difference, because the outermost anchor wins.
///
/// Schemas and everything they refer to outlive evaluations, so none of it is retained. Threads
/// that share a schema would otherwise spend most of their time competing for reference counts.
struct DynamicScope {
  private struct Resource {
    let context: Unmanaged<Context>
    /// The resource that the document is found by.
    let base: Unmanaged<SchemaResource>
    /// Its index in ``knownResources``.
    let index: Int
    /// Tells the resource from others that took the same place in the list before or after it.
    let number: Int

    func isIn(_ other: Context) -> Bool {
      context._withUnsafeGuaranteedRef { $0.sharesStorage(with: other) }
    }
  }

  /// A resource that the evaluation has entered before.
  private struct KnownResource {
    let resource: ObjectIdentifier
    let version: Int
    let hasAnchors: Bool
    var isInScope = false
  }

  /// Where an evaluation is, to return to after evaluating a subschema.
  struct Mark {
    fileprivate let count: Int
    fileprivate let context: Unmanaged<Context>?
    fileprivate let resource: ObjectIdentifier?
    fileprivate let resourceVersion: Int
  }

  /// Something in the scope that a decision was based on.
  struct Dependency: Sendable {
    fileprivate let anchorVersion: Int
    /// The resource with the outermost anchor of some name.
    fileprivate let resource: (index: Int, number: Int)?
  }

  private var resources: ContiguousArray<Resource> = []
  /// How many resources have been entered altogether.
  private var resourceCount = 0
  private var knownResources: ContiguousArray<KnownResource> = []
  /// The anchors of the known resources, apart from them so that reading the rest is trivial.
  private var knownAnchors: ContiguousArray<ResourceAnchors?> = []

  /// The context that ``anchorVersion`` belongs to.
  private var context: Unmanaged<Context>?
  /// Changes when anchors are added to the context, which compiling a schema can do.
  private(set) var anchorVersion = 0

  /// The resource of the schema that is being evaluated, and the version of its anchors that is
  /// in scope.
  private var resource: ObjectIdentifier?
  private var resourceVersion = 0

  var count: Int { resources.count }

  init() {}

  /// Creates a scope for schemas of a context, whose anchors are known up to a version.
  init(context: Context, anchorVersion: Int) {
    self.context = Unmanaged.passUnretained(context)
    self.anchorVersion = anchorVersion
  }

  /// Takes note of anchors that were added to the context, after compiling a schema.
  mutating func refresh(_ context: Context) {
    self.context = Unmanaged.passUnretained(context)
    anchorVersion = context.dynamicAnchorVersion
  }

  /// Takes note of the anchors that were in the context at a known version.
  @inline(__always)
  mutating func update(to version: Int, in context: Context) {
    if version > anchorVersion || !isCurrent(context) { refresh(context) }
  }

  @inline(__always)
  private func isCurrent(_ other: Context) -> Bool {
    guard let context else { return false }
    return context.toOpaque() == Unmanaged.passUnretained(other).toOpaque()
      || context._withUnsafeGuaranteedRef { $0.sharesStorage(with: other) }
  }

  /// Enters a schema until ``leave(to:)`` is called with the result.
  @inline(__always)
  mutating func enter(_ schema: CompiledSchema) -> Mark {
    let mark = Mark(
      count: resources.count,
      context: context,
      resource: resource,
      resourceVersion: resourceVersion
    )
    // Most schemas are in the same resource as the ones around them.
    if ObjectIdentifier(schema.resource) != resource || resourceVersion != anchorVersion {
      move(to: schema)
    }
    return mark
  }

  @inline(__always)
  mutating func leave(to mark: Mark) {
    if resources.count > mark.count { removeResources(downTo: mark.count) }
    if let context = mark.context, context.toOpaque() != self.context?.toOpaque() {
      refresh(context.takeUnretainedValue())
    }
    resource = mark.resource
    resourceVersion = mark.resourceVersion
  }

  private mutating func move(to schema: CompiledSchema) {
    if !isCurrent(schema.context) { refresh(schema.context) }
    resource = ObjectIdentifier(schema.resource)
    resourceVersion = anchorVersion

    // Few schemas use dynamic anchors at all.
    guard anchorVersion > 0 else { return }
    let index = knownIndex(of: schema)
    guard knownResources[index].hasAnchors, !knownResources[index].isInScope else { return }
    knownResources[index].isInScope = true
    resources.append(
      Resource(
        context: Unmanaged.passUnretained(schema.context),
        base: Unmanaged.passUnretained(schema.base),
        index: index,
        number: resourceCount
      )
    )
    resourceCount += 1
  }

  /// The index of a schema's resource among the known ones. Looking its anchors up involves a
  /// lock that all evaluations share.
  private mutating func knownIndex(of schema: CompiledSchema) -> Int {
    for index in knownResources.indices
    where knownResources[index].resource == resource
      && knownResources[index].version == anchorVersion
    {
      return index
    }
    let anchors = schema.resource.anchors(in: schema.context, version: anchorVersion)
    knownAnchors.append(anchors)
    knownResources.append(
      KnownResource(
        resource: ObjectIdentifier(schema.resource),
        version: anchorVersion,
        hasAnchors: anchors != nil
      )
    )
    return knownResources.count - 1
  }

  private mutating func removeResources(downTo count: Int) {
    while resources.count > count {
      knownResources[resources.removeLast().index].isInScope = false
    }
  }

  /// A dependency on which anchors exist, whether or not they are in scope.
  var dependencyOnAnchors: Dependency { Dependency(anchorVersion: anchorVersion, resource: nil) }

  /// A dependency on everything in the scope, so a decision has to be made again every time.
  var dependencyOnEverything: Dependency {
    Dependency(anchorVersion: anchorVersion, resource: (resources.count, -1))
  }

  /// Whether a decision that was based on the scope would still be the same.
  ///
  /// While a resource is in scope, so are the ones around it, so the anchors that come before its
  /// own don't change.
  @inline(__always)
  func isUnchanged(_ dependency: Dependency) -> Bool {
    guard dependency.anchorVersion == anchorVersion else { return false }
    guard let (index, number) = dependency.resource else { return true }
    return index < resources.count && resources[index].number == number
  }

  /// The outermost anchor with a name, and the resource that leads to the document it is in.
  func anchor(
    named name: String,
    in context: Context
  ) -> (base: SchemaResource, anchor: ResourceAnchor, dependency: Dependency)? {
    for (index, resource) in resources.enumerated() where resource.isIn(context) {
      if let anchor = knownAnchors[resource.index]?[name] {
        let dependency = Dependency(
          anchorVersion: anchorVersion,
          resource: (index, resource.number)
        )
        return (resource.base.takeUnretainedValue(), anchor, dependency)
      }
    }
    return nil
  }

  /// Whether the resources entered since there were `count` declare anchors with names that
  /// weren't in scope before.
  func hasNewAnchors(in context: Context, since count: Int) -> Bool {
    guard resources.count > count else { return false }
    func names(_ resource: Resource) -> [String] {
      guard resource.isIn(context), let anchors = knownAnchors[resource.index] else { return [] }
      return Array(anchors.names)
    }
    let known = Set(resources[..<count].flatMap(names))
    return resources[count...].flatMap(names).contains { !known.contains($0) }
  }
}
