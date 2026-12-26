/// A stack whose top elements can be moved out in bulk.
///
/// The parser pushes every value and key it reads here and later moves the children of each
/// container into their final storage in one step. An `Array` would check for unique ownership
/// on every push and could only give elements up one at a time.
struct ParserStack<Element>: ~Copyable {
  private var base: UnsafeMutablePointer<Element>
  private var capacity: Int
  private var isOnHeap = false
  private(set) var count = 0

  /// Starts in `scratch`, which must outlive the stack, and moves to the heap once that is full.
  init(scratch: UnsafeMutableBufferPointer<Element>) {
    base = scratch.baseAddress!
    capacity = scratch.count
  }

  deinit {
    base.deinitialize(count: count)
    if isOnHeap { base.deallocate() }
  }

  var top: Element? { count == 0 ? nil : base[count - 1] }

  @inline(__always)
  mutating func push(_ element: consuming Element) {
    if count == capacity { grow() }
    (base + count).initialize(to: element)
    count += 1
  }

  @inline(never)
  private mutating func grow() {
    let larger = UnsafeMutablePointer<Element>.allocate(capacity: capacity * 2)
    larger.moveInitialize(from: base, count: count)
    if isOnHeap { base.deallocate() }
    base = larger
    isOnHeap = true
    capacity *= 2
  }

  /// Removes the top `count` elements, which the caller must move out or deinitialize before
  /// pushing again.
  mutating func pop(_ count: Int) -> UnsafeMutablePointer<Element> {
    self.count -= count
    return base + self.count
  }

  mutating func pop() {
    pop(1).deinitialize(count: 1)
  }

  /// Moves the top `count` elements into a new array.
  mutating func popArray(_ count: Int) -> [Element] {
    let elements = pop(count)
    // Short arrays, such as coordinate pairs, are common enough for a literal to pay off.
    switch count {
    case 1: return [elements.move()]
    case 2: return [elements.move(), (elements + 1).move()]
    case 3: return [elements.move(), (elements + 1).move(), (elements + 2).move()]
    default:
      return Array(unsafeUninitializedCapacity: count) { buffer, initializedCount in
        buffer.baseAddress!.moveInitialize(from: elements, count: count)
        initializedCount = count
      }
    }
  }
}
