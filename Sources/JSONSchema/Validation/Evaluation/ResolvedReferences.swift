/// The targets of the references that evaluations of a schema have followed.
///
/// All evaluations of a schema share its resolvers, which need a lock. Remembering their answers
/// makes following a reference repeatedly cheap, and it keeps threads from waiting for each other.
struct ResolvedReferences: Sendable {
  struct Target: Sendable {
    let schema: Unmanaged<CompiledSchema>
    /// What determined where a `$dynamicRef` leads, which is only valid as long as this is.
    var scope: DynamicScope.Dependency?
  }

  private struct Entry: Sendable {
    let reference: ObjectIdentifier
    let target: Target
  }

  /// A hash table with linear probing, whose size is a power of two.
  private var entries: ContiguousArray<Entry?> = []
  private var count = 0
  /// How many times a target was added or replaced.
  private(set) var changeCount = 0

  subscript(reference: ObjectIdentifier) -> Target? {
    @inline(__always)
    get {
      guard !entries.isEmpty else { return nil }
      var index = firstIndex(of: reference)
      while let entry = entries[index] {
        if entry.reference == reference { return entry.target }
        index = (index + 1) & (entries.count - 1)
      }
      return nil
    }
    set {
      guard let newValue else { return }
      changeCount += 1
      if count * 4 >= entries.count * 3 { grow() }
      insert(Entry(reference: reference, target: newValue))
    }
  }

  @inline(__always)
  private func firstIndex(of reference: ObjectIdentifier) -> Int {
    // Objects are aligned, so the lowest bits of their addresses don't say anything.
    let address = UInt(bitPattern: reference)
    let hash = (address >> 4) &* UInt(truncatingIfNeeded: 0x9E37_79B9_7F4A_7C15 as UInt64)
    return Int(truncatingIfNeeded: hash >> UInt(UInt.bitWidth / 2)) & (entries.count - 1)
  }

  private mutating func insert(_ entry: Entry) {
    var index = firstIndex(of: entry.reference)
    while let existing = entries[index], existing.reference != entry.reference {
      index = (index + 1) & (entries.count - 1)
    }
    if entries[index] == nil { count += 1 }
    entries[index] = entry
  }

  private mutating func grow() {
    let old = entries
    entries = ContiguousArray(repeating: nil, count: max(old.count * 2, 8))
    count = 0
    for case let entry? in old { insert(entry) }
  }
}
