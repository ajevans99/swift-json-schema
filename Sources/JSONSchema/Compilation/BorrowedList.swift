/// A list of values that don't own anything, in memory that its owner has to deallocate.
///
/// Going through an array retains it, except in methods of the object it belongs to. Threads that
/// share a schema would compete for the reference count of each one.
struct BorrowedList<Element: BitwiseCopyable & Sendable>: @unchecked Sendable {
  private var elements: UnsafeMutablePointer<Element>?
  private(set) var count = 0

  var isEmpty: Bool { count == 0 }

  /// Adds an element to a list that can't get longer than its `capacity`, which has to be the
  /// same each time.
  mutating func append(_ element: Element, capacity: Int) {
    precondition(count < capacity)
    let elements = elements ?? .allocate(capacity: capacity)
    (elements + count).initialize(to: element)
    self.elements = elements
    count += 1
  }

  /// Frees the memory. Nothing may use the list or a copy of it afterwards.
  func deallocate() { elements?.deallocate() }

  subscript(index: Int) -> Element {
    @inline(__always)
    get {
      precondition(index < count)
      return elements.unsafelyUnwrapped[index]
    }
  }
}
