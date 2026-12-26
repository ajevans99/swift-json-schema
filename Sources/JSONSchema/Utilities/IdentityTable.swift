/// Values for objects, which takes less time to search than a dictionary.
struct IdentityTable<Value: Sendable>: Sendable {
  private struct Entry: Sendable {
    let object: ObjectIdentifier
    let value: Value
  }

  /// A hash table with linear probing, whose size is a power of two.
  private var entries: ContiguousArray<Entry?> = []
  private var count = 0

  subscript(object: ObjectIdentifier) -> Value? {
    @inline(__always)
    get {
      guard !entries.isEmpty else { return nil }
      var index = firstIndex(of: object)
      while let entry = entries[index] {
        if entry.object == object { return entry.value }
        index = (index + 1) & (entries.count - 1)
      }
      return nil
    }
  }

  mutating func set(_ value: Value, for object: ObjectIdentifier) {
    if count * 4 >= entries.count * 3 { grow() }
    insert(Entry(object: object, value: value))
  }

  @inline(__always)
  private func firstIndex(of object: ObjectIdentifier) -> Int {
    // Objects are aligned, so the lowest bits of their addresses don't say anything.
    let address = UInt(bitPattern: object)
    let hash = (address >> 4) &* UInt(truncatingIfNeeded: 0x9E37_79B9_7F4A_7C15 as UInt64)
    return Int(truncatingIfNeeded: hash >> UInt(UInt.bitWidth / 2)) & (entries.count - 1)
  }

  private mutating func insert(_ entry: Entry) {
    var index = firstIndex(of: entry.object)
    while let existing = entries[index], existing.object != entry.object {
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
