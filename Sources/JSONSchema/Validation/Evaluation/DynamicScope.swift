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

/// The resources that an evaluation has entered, outermost first.
///
/// A resource is in scope from the first of its schemas that the evaluation enters. Entering it
/// again further in makes no difference, because the outermost anchor wins.
///
/// Schemas and everything they refer to outlive evaluations, so none of it is retained. Threads
/// that share a schema would otherwise spend most of their time competing for reference counts.
/// For the same reason, the anchors of the resources are only looked up when one is needed.
struct DynamicScope {
  private struct Resource {
    let resource: Unmanaged<SchemaResource>
    /// The resource that the document is found by.
    let base: Unmanaged<SchemaResource>
    let context: Unmanaged<Context>
    /// Tells the resource from others that took the same place in the scope before or after it.
    let number: Int

    var identifier: ObjectIdentifier { ObjectIdentifier(resource) }

    func isIn(_ other: Unmanaged<Context>) -> Bool {
      context.toOpaque() == other.toOpaque()
        || context._withUnsafeGuaranteedRef { context in
          other._withUnsafeGuaranteedRef { context.sharesStorage(with: $0) }
        }
    }
  }

  /// Where an evaluation is, to return to after evaluating a subschema.
  struct Mark {
    fileprivate let count: Int
    fileprivate let context: Unmanaged<Context>?
    fileprivate let resource: ObjectIdentifier?
  }

  /// What a decision about a `$dynamicRef` was based on.
  struct Dependency: Sendable {
    fileprivate enum Basis: Sendable {
      /// Which anchors exist, whether or not they are in scope.
      case anchors
      /// The outermost resource of the context.
      case outermost(ObjectIdentifier)
      /// All resources up to one.
      case enclosing(index: Int, number: Int)
      /// The whole scope, so the decision has to be made again every time.
      case everything
    }

    fileprivate let anchorVersion: Int
    fileprivate let basis: Basis

    /// Whether it means anything to other evaluations.
    var isTransferable: Bool {
      switch basis {
      case .anchors, .outermost: true
      case .enclosing, .everything: false
      }
    }

    func isAsRecent(as other: Dependency) -> Bool { anchorVersion >= other.anchorVersion }
  }

  /// The outermost resource, which is the only one of most schemas.
  private var outermost: Resource?
  private var others: ContiguousArray<Resource> = []
  private(set) var count = 0
  /// How many resources have been entered altogether.
  private var enteredCount = 0

  /// The context that ``anchorVersion`` belongs to.
  private var context: Unmanaged<Context>?
  /// Changes when anchors are added to the context, which compiling a schema can do.
  private(set) var anchorVersion = 0
  /// The resource of the schema that is being evaluated.
  private var resource: ObjectIdentifier?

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
    let mark = Mark(count: count, context: context, resource: resource)
    // Most schemas are in the same resource as the ones around them.
    if ObjectIdentifier(schema.resource) != resource { move(to: schema) }
    return mark
  }

  @inline(__always)
  mutating func leave(to mark: Mark) {
    if count > mark.count { removeResources(downTo: mark.count) }
    if let context = mark.context, context.toOpaque() != self.context?.toOpaque() {
      refresh(context.takeUnretainedValue())
    }
    resource = mark.resource
  }

  private mutating func move(to schema: CompiledSchema) {
    if !isCurrent(schema.context) { refresh(schema.context) }
    let identifier = ObjectIdentifier(schema.resource)
    resource = identifier

    if let outermost {
      // Few schemas use dynamic anchors at all.
      guard anchorVersion > 0, outermost.identifier != identifier,
        !others.contains(where: { $0.identifier == identifier })
      else { return }
    }
    let entered = Resource(
      resource: Unmanaged.passUnretained(schema.resource),
      base: Unmanaged.passUnretained(schema.base),
      context: Unmanaged.passUnretained(schema.context),
      number: enteredCount
    )
    if outermost == nil {
      outermost = entered
    } else {
      if others.isEmpty { others.reserveCapacity(8) }
      others.append(entered)
    }
    count += 1
    enteredCount += 1
  }

  private mutating func removeResources(downTo count: Int) {
    if count == 0 { outermost = nil }
    others.removeLast(others.count - max(count - 1, 0))
    self.count = count
  }

  private func resource(at index: Int) -> Resource? {
    guard index < count else { return nil }
    return index == 0 ? outermost : others[index - 1]
  }

  // MARK: - Decisions

  /// A dependency on which anchors exist, whether or not they are in scope.
  var dependencyOnAnchors: Dependency { Dependency(anchorVersion: anchorVersion, basis: .anchors) }

  /// A dependency on everything in the scope.
  var dependencyOnEverything: Dependency {
    Dependency(anchorVersion: anchorVersion, basis: .everything)
  }

  /// Whether a decision that was based on the scope would still be the same.
  ///
  /// While a resource is in scope, so are the ones around it, so the anchors that come before its
  /// own don't change.
  @inline(__always)
  func isUnchanged(_ dependency: Dependency) -> Bool {
    guard dependency.anchorVersion == anchorVersion else { return false }
    switch dependency.basis {
    case .anchors: return true
    case .outermost(let resource): return isOutermost(resource)
    case .enclosing(let index, let number): return resource(at: index)?.number == number
    case .everything: return false
    }
  }

  /// Whether a resource of the current context comes before all others of the context.
  @inline(__always)
  func isOutermost(_ resource: ObjectIdentifier) -> Bool {
    outermost?.identifier == resource || isOutermostOfContext(resource)
  }

  /// Only metaschemas have another context than the schemas that refer to them.
  @inline(never)
  private func isOutermostOfContext(_ resource: ObjectIdentifier) -> Bool {
    guard let context, let outermost, !outermost.isIn(context) else { return false }
    return others.first { $0.isIn(context) }?.identifier == resource
  }

  /// The outermost anchor with a name, and the resource that leads to the document it is in.
  func anchor(
    named name: String,
    in context: Context
  ) -> (base: SchemaResource, anchor: ResourceAnchor, dependency: Dependency)? {
    var isOutermost = true
    for index in 0 ..< count {
      guard let resource = resource(at: index), resource.isIn(.passUnretained(context)) else {
        continue
      }
      if let anchor = anchors(of: resource)?[name] {
        let dependency = Dependency(
          anchorVersion: anchorVersion,
          basis: isOutermost
            ? .outermost(resource.identifier) : .enclosing(index: index, number: resource.number)
        )
        return (resource.base.takeUnretainedValue(), anchor, dependency)
      }
      isOutermost = false
    }
    return nil
  }

  /// Whether the resources entered since there were `count` declare anchors with names that
  /// weren't in scope before.
  func hasNewAnchors(in context: Context, since count: Int) -> Bool {
    guard self.count > count else { return false }
    func names(_ indices: Range<Int>) -> [String] {
      indices.flatMap { index -> [String] in
        guard let resource = resource(at: index), resource.isIn(.passUnretained(context)) else {
          return []
        }
        return anchors(of: resource).map { Array($0.names) } ?? []
      }
    }
    let known = Set(names(0 ..< count))
    return names(count ..< self.count).contains { !known.contains($0) }
  }

  private func anchors(of resource: Resource) -> ResourceAnchors? {
    let context = resource.context.takeUnretainedValue()
    return resource.resource.takeUnretainedValue()
      .anchors(
        in: context,
        version: isCurrent(context) ? anchorVersion : context.dynamicAnchorVersion
      )
  }
}

extension ObjectIdentifier {
  fileprivate init(_ object: Unmanaged<SchemaResource>) {
    self = object._withUnsafeGuaranteedRef { ObjectIdentifier($0) }
  }
}
