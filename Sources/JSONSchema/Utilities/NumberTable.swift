/// Values for numbers or objects, which takes less time to search than a dictionary.
struct NumberTable<Value: Sendable>: Sendable {
  private struct Entry: Sendable {
    let key: UInt64
    let value: Value
  }

  /// A hash table with linear probing, whose size is a power of two.
  private var entries: ContiguousArray<Entry?> = []
  private var count = 0
  /// What a key is multiplied with to find its entry.
  private var factor = usualFactor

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
    if count * 4 >= entries.count * 3 { rebuild(size: max(entries.count * 2, 8)) }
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
    // Only the uppermost bits of the product depend on the whole key.
    let excess = UInt64(entries.count).leadingZeroBitCount + 1
    return Int(truncatingIfNeeded: (key &* factor) &>> UInt64(truncatingIfNeeded: excess))
  }

  private mutating func insert(_ entry: Entry) {
    var index = firstIndex(of: entry.key)
    var collisions = 0
    while let existing = entries[index], existing.key != entry.key {
      index = (index + 1) & (entries.count - 1)
      collisions += 1
    }
    if entries[index] == nil { count += 1 }
    entries[index] = entry

    // Someone must have chosen the keys for that, which takes knowing the factor.
    if collisions > 256, factor == usualFactor {
      factor = .random(in: 0 ... .max) | 1
      rebuild(size: entries.count)
    }
  }

  private mutating func rebuild(size: Int) {
    let old = entries
    entries = ContiguousArray(repeating: nil, count: size)
    count = 0
    for case let entry? in old { insert(entry) }
  }
}

private let usualFactor: UInt64 = 0x9E37_79B9_7F4A_7C15
