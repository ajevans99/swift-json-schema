/// One object for each of some types.
///
/// This is for other modules, in which using a ``LockIsolated`` of their own would take several
/// times as long, because the compiler can only specialize it for its values in this one.
package struct SharedInstances: Sendable {
  package typealias Instance = any Sendable & AnyObject

  private let instances = LockIsolated<[ObjectIdentifier: Instance]>([:])

  package init() {}

  package subscript(id: ObjectIdentifier) -> Instance? {
    get { instances.read { $0[id] } }
    nonmutating set { instances.withLock { $0[id] = newValue } }
  }
}
