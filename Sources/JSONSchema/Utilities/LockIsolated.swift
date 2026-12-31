#if canImport(Darwin)
  import os
#else
  import Synchronization
#endif

#if DEBUG
  /// Test-only acquisition observation, with no release-path cost.
  enum LockAcquisitionProbe {
    @TaskLocal static var observe: (@Sendable () -> Void)?
  }
#endif

/// A value that may be read and mutated from any thread, one thread at a time.
///
/// This is the package's only primitive for shared mutable state. It is `Sendable` without any
/// `@unchecked` annotation of its own: Darwin builds wrap `OSAllocatedUnfairLock`, which is
/// available back to the package's minimum deployment targets, and other platforms wrap
/// `Synchronization.Mutex`. The lock and the value share one allocation, so a `LockIsolated`
/// costs a single heap object however many types hold it.
///
/// The lock is not recursive. The closure passed to ``withLock(_:)`` must not touch this
/// `LockIsolated` again, and should not call into code that might. Keep critical sections to
/// the state itself and do any slow or re-entrant work, such as compiling a schema, outside
/// the lock, publishing the result afterwards.
///
/// Do not guard a zero-size `Value`, such as a single-case enum: it has nothing to protect, and
/// its storage shares an address with the lock word, which ThreadSanitizer reports as a race.
package struct LockIsolated<Value: Sendable>: Sendable {
  #if canImport(Darwin)
    private let lock: OSAllocatedUnfairLock<Value>

    package init(_ value: Value) {
      // The checked initializer only accepts `sending` values; `Value` is already `Sendable`.
      lock = OSAllocatedUnfairLock(uncheckedState: value)
    }

    package func withLock<Result: Sendable, Failure: Error>(
      _ body: (inout Value) throws(Failure) -> Result
    ) throws(Failure) -> Result {
      #if DEBUG
        LockAcquisitionProbe.observe?()
      #endif
      // The checked `withLock` demands a `@Sendable` closure, which would forbid capturing
      // the caller's locals even though the closure never outlives this call.
      let result: Swift.Result<Result, Failure> = lock.withLockUnchecked { value in
        Swift.Result { () throws(Failure) -> Result in try body(&value) }
      }
      return try result.get()
    }
  #else
    private final class Storage: Sendable {
      let mutex: Mutex<Value>
      init(_ value: Value) { mutex = Mutex(value) }
    }

    private let storage: Storage

    package init(_ value: Value) { storage = Storage(value) }

    package func withLock<Result: Sendable, Failure: Error>(
      _ body: (inout Value) throws(Failure) -> Result
    ) throws(Failure) -> Result {
      #if DEBUG
        LockAcquisitionProbe.observe?()
      #endif
      return try storage.mutex.withLock {
        (value: inout sending Value) throws(Failure) -> sending Result in
        try body(&value)
      }
    }
  #endif

  /// Reads the state in place, without copying it out of the lock.
  package func read<Result: Sendable>(_ body: (borrowing Value) -> Result) -> Result {
    withLock { body($0) }
  }
}
