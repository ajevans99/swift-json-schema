/// The targets of the references that evaluations of a schema have followed.
///
/// All evaluations of a schema share its resolvers, which need a lock. Remembering their answers
/// makes following a reference repeatedly cheap, and it keeps threads from waiting for each other.
struct ResolvedReferences: Sendable {
  struct Target: Sendable {
    let schema: Unmanaged<CompiledSchema>
    /// What the target depends on.
    let scope: DynamicScope.Dependency
  }

  private var targets = IdentityTable<Target>()
  /// How many times a target was added or replaced.
  private(set) var changeCount = 0
  /// Whether none of the schema's references has any effect on others, or the other way around.
  /// That is only looked into once it matters.
  var areSelfContained: Bool?

  subscript(reference: ObjectIdentifier) -> Target? {
    @inline(__always)
    get { targets[reference] }
    set {
      guard let newValue else { return }
      changeCount += 1
      targets.set(newValue, for: reference)
    }
  }
}
