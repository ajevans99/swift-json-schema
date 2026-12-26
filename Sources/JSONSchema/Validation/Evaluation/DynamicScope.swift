import Foundation

/// A `$dynamicAnchor`.
final class ResourceAnchor: Sendable {
  let pointer: JSONPointer
  let baseURI: URL
  /// The first version of the context's anchors that includes it.
  let version: Int

  init(pointer: JSONPointer, baseURI: URL, version: Int) {
    self.pointer = pointer
    self.baseURI = baseURI
    self.version = version
  }
}

/// The `$dynamicAnchor`s of one schema resource, by name.
final class ResourceAnchors: Sendable {
  private let anchors: [String: ResourceAnchor]

  init(_ anchors: [String: ResourceAnchor] = [:]) {
    self.anchors = anchors
  }

  /// The anchor with a name, unless it was only declared after a version of the context's anchors.
  subscript(name: String, version version: Int) -> ResourceAnchor? {
    guard let anchor = anchors[name], anchor.version <= version else { return nil }
    return anchor
  }

  func names(version: Int) -> [String] {
    anchors.compactMap { $0.value.version <= version ? $0.key : nil }
  }

  func adding(_ anchor: ResourceAnchor, named name: String) -> ResourceAnchors {
    ResourceAnchors(anchors.merging([name: anchor]) { existing, _ in existing })
  }
}

/// The resources that an evaluation has entered, outermost first.
///
/// A resource is in scope from the first of its schemas that the evaluation enters. Entering it
/// again further in makes no difference, because the outermost anchor wins, unless it has gained
/// anchors since: those are in scope from then on.
///
/// Schemas and everything they refer to outlive evaluations, so none of it is retained. Threads
/// that share a schema would otherwise spend most of their time competing for reference counts.
/// For the same reason, the anchors of the resources are only looked up when one is needed.
///
/// Compiling a schema can add anchors to the context at any time. An evaluation only sees the ones
/// of the version that it knows, so that another one can get to the same outcome later. It gets to
/// know others when it follows a reference that led to them.
struct DynamicScope {
  private struct Resource {
    let resource: Unmanaged<SchemaResource>
    /// The resource that the document is found by.
    let base: Unmanaged<SchemaResource>
    let context: Unmanaged<Context>
    /// The version of the context's anchors that the evaluation knew when it entered the resource.
    let anchorVersion: Int
    /// Tells the resource from others that took the same place in the scope before or after it.
    let number: Int

    var identifier: ObjectIdentifier { ObjectIdentifier(resource) }

    var anchors: ResourceAnchors? {
      resource.takeUnretainedValue()
        .anchors(in: context.takeUnretainedValue(), version: anchorVersion)
    }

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
    fileprivate let anchorVersion: Int
    fileprivate let resource: ObjectIdentifier?
  }

  /// What the target of a reference was based on.
  struct Dependency: Sendable {
    fileprivate enum Basis: Sendable {
      /// Nothing that can change once the reference is resolved.
      case nothing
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

    /// Creates the dependency of a reference that only has one target. Evaluations have to know a
    /// version of the anchors that includes the ones of the target.
    init(anchorVersion: Int) {
      self.anchorVersion = anchorVersion
      self.basis = .nothing
    }

    fileprivate init(anchorVersion: Int, basis: Basis) {
      self.anchorVersion = anchorVersion
      self.basis = basis
    }

    /// Whether it means anything to other evaluations.
    var isTransferable: Bool {
      switch basis {
      case .nothing, .anchors, .outermost: true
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
  /// The version of the context's anchors that the evaluation knows.
  private(set) var anchorVersion = 0
  /// The resource of the schema that is being evaluated, unless it has gained anchors since it was
  /// entered.
  private var resource: ObjectIdentifier?

  init() {}

  /// Creates a scope for schemas of a context that knows a version of its anchors.
  init(context: Context, anchorVersion: Int) {
    self.context = Unmanaged.passUnretained(context)
    self.anchorVersion = anchorVersion
  }

  /// Takes note of anchors that were added to the context, after compiling a schema.
  mutating func refresh(_ context: Context) {
    self.context = Unmanaged.passUnretained(context)
    anchorVersion = context.dynamicAnchorVersion
    resource = nil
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
    let mark = Mark(
      count: count,
      context: context,
      anchorVersion: anchorVersion,
      resource: resource
    )
    // Most schemas are in the same resource as the ones around them.
    if ObjectIdentifier(schema.resource) != resource { move(to: schema) }
    return mark
  }

  @inline(__always)
  mutating func leave(to mark: Mark) {
    if count > mark.count { removeResources(downTo: mark.count) }
    if let context = mark.context, context.toOpaque() != self.context?.toOpaque() {
      leaveContext(to: mark)
    }
    resource = anchorVersion == mark.anchorVersion ? mark.resource : nil
  }

  @inline(never)
  private mutating func leaveContext(to mark: Mark) {
    guard let context = mark.context, !context._withUnsafeGuaranteedRef({ isCurrent($0) }) else {
      return
    }
    self.context = context
    anchorVersion = mark.anchorVersion
  }

  private mutating func move(to schema: CompiledSchema) {
    if !isCurrent(schema.context) { refresh(schema.context) }
    let identifier = ObjectIdentifier(schema.resource)
    resource = identifier

    if let outermost {
      // Few schemas use dynamic anchors at all.
      guard anchorVersion > 0 else { return }
      func isEntered(_ entered: Resource) -> Bool {
        entered.identifier == identifier && entered.anchorVersion == anchorVersion
      }
      if isEntered(outermost) || others.contains(where: isEntered) { return }
    }
    let entered = Resource(
      resource: Unmanaged.passUnretained(schema.resource),
      base: Unmanaged.passUnretained(schema.base),
      context: Unmanaged.passUnretained(schema.context),
      anchorVersion: anchorVersion,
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
    if case .nothing = dependency.basis { return dependency.anchorVersion <= anchorVersion }
    guard dependency.anchorVersion == anchorVersion else { return false }
    switch dependency.basis {
    case .nothing, .anchors: return true
    case .outermost(let resource): return isOutermost(resource, enteredAt: anchorVersion)
    case .enclosing(let index, let number): return resource(at: index)?.number == number
    case .everything: return false
    }
  }

  /// Whether a resource of the current context comes before all others of the context, with at
  /// least the anchors that it had at some version.
  @inline(__always)
  func isOutermost(_ resource: ObjectIdentifier, enteredAt version: Int = 0) -> Bool {
    if let outermost, outermost.identifier == resource { return outermost.anchorVersion >= version }
    return isOutermostOfContext(resource, enteredAt: version)
  }

  /// Only metaschemas have another context than the schemas that refer to them.
  @inline(never)
  private func isOutermostOfContext(_ resource: ObjectIdentifier, enteredAt version: Int) -> Bool {
    guard let context, let outermost, !outermost.isIn(context),
      let first = others.first(where: { $0.isIn(context) })
    else { return false }
    return first.identifier == resource && first.anchorVersion >= version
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
      if let anchor = resource.anchors?[name, version: resource.anchorVersion] {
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
        return resource.anchors?.names(version: resource.anchorVersion) ?? []
      }
    }
    let known = Set(names(0 ..< count))
    return names(count ..< self.count).contains { !known.contains($0) }
  }
}

extension ObjectIdentifier {
  fileprivate init(_ object: Unmanaged<SchemaResource>) {
    self = object._withUnsafeGuaranteedRef { ObjectIdentifier($0) }
  }
}
