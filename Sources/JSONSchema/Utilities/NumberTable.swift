/// Values for numbers or objects, which takes less time to search than a dictionary.
struct NumberTable<Value: Sendable>: Sendable {
  private struct Entry: Sendable {
    let key: UInt64
    let value: Value
  }

  /// A hash table with linear probing, whose size is a power of two.
  private var entries: ContiguousArray<Entry?> = []
  private var count = 0

  init() {}

  /// Creates a table with space for some number of values.
  init(minimumCapacity: Int) {
    var size = 8
    while size * 3 < minimumCapacity * 4 { size *= 2 }
    entries = ContiguousArray(repeating: nil, count: size)
  }

  subscript(key: UInt64) -> Value? {
    @inline(__always)
    get {
      guard !entries.isEmpty else { return nil }
      var index = firstIndex(of: key)
      while let entry = entries[index] {
        if entry.key == key { return entry.value }
        index = (index + 1) & (entries.count - 1)
      }
      return nil
    }
  }

  mutating func set(_ value: Value, for key: UInt64) {
    if count * 4 >= entries.count * 3 { grow() }
    insert(Entry(key: key, value: value))
  }

  subscript(object: ObjectIdentifier) -> Value? {
    @inline(__always)
    get { self[UInt64(UInt(bitPattern: object))] }
  }

  mutating func set(_ value: Value, for object: ObjectIdentifier) {
    set(value, for: UInt64(UInt(bitPattern: object)))
  }

  @inline(__always)
  private func firstIndex(of key: UInt64) -> Int {
    // Only the upper half of the product depends on the whole key.
    let hash = (key ^ key >> 32) &* 0x9E37_79B9_7F4A_7C15
    return Int(truncatingIfNeeded: hash >> 32) & (entries.count - 1)
  }

  private mutating func insert(_ entry: Entry) {
    var index = firstIndex(of: entry.key)
    while let existing = entries[index], existing.key != entry.key {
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
