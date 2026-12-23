import Foundation

/// A thread-safe wrapper that uses a lock to protect access to a mutable value.
///
/// This type provides a simple way to make a value safe to access from multiple threads
/// by wrapping it in a lock. Access to the value is controlled through the `withLock` method.
final class LockIsolated<Value>: @unchecked Sendable {
  private var value: Value
  private let lock = NSRecursiveLock()

  init(_ value: @autoclosure @Sendable () throws -> Value) rethrows {
    self.value = try value()
  }

  /// Mutates a copy of the value, so `operation` may safely re-enter this lock.
  ///
  /// Copying defeats copy-on-write uniqueness. Prefer ``mutate(_:)`` for leaf operations.
  func withLock<T: Sendable>(
    _ operation: @Sendable (inout Value) throws -> T
  ) rethrows -> T {
    lock.lock()
    defer { lock.unlock() }
    var value = self.value
    defer { self.value = value }
    return try operation(&value)
  }

  /// Reads the value without copying it back. `operation` may re-enter this lock.
  func read<T>(_ operation: (Value) throws -> T) rethrows -> T {
    lock.lock()
    defer { lock.unlock() }
    return try operation(value)
  }

  /// Mutates the value in place, keeping its storage uniquely referenced.
  ///
  /// `operation` must not re-enter this lock, because that would overlap the exclusive access.
  func mutate<T>(_ operation: (inout Value) throws -> T) rethrows -> T {
    lock.lock()
    defer { lock.unlock() }
    return try operation(&value)
  }
}

/// A fixed set of locks shared by objects that only need to guard tiny critical sections.
///
/// This avoids allocating a lock per object. Critical sections must not take another striped lock.
enum StripedLock {
  private static let locks: [NSLock] = (0 ..< 64).map { _ in NSLock() }

  static func lock(for object: AnyObject) -> NSLock {
    let address = UInt(bitPattern: ObjectIdentifier(object).hashValue)
    return locks[Int((address >> 4) % UInt(locks.count))]
  }
}
