import OrderedJSON

/// Finds the positions of names in a fixed list. If one is in it several times, any of them counts.
///
/// Looking up every member of every object is a large part of validation. This takes a fraction of
/// the time of a `Dictionary`, whose hash function is made to withstand attacks.
struct NameTable: Sendable {
  private struct Slot: Sendable {
    let hash: UInt32
    /// The position of the name, or -1.
    let position: Int32
  }

  private let names: ContiguousArray<JSONKey>
  /// A hash table with linear probing, whose size is a power of two.
  private let slots: ContiguousArray<Slot>
  /// Used instead if there are too many collisions, which has to be on purpose.
  private let dictionary: [JSONKey: Int]?

  init(_ names: some Sequence<JSONKey>) {
    let names = ContiguousArray(names)
    self.names = names

    var capacity = 4
    while capacity < names.count * 2 { capacity *= 2 }
    var slots = ContiguousArray(repeating: Slot(hash: 0, position: -1), count: capacity)
    for (position, name) in names.enumerated() {
      let hash = Self.hash(name)
      var index = Int(truncatingIfNeeded: hash) & (capacity - 1)
      var probes = 0
      while slots[index].position >= 0 {
        index = (index + 1) & (capacity - 1)
        probes += 1
      }
      guard probes <= 128 else {
        self.slots = []
        self.dictionary = Dictionary(zip(names, names.indices)) { first, _ in first }
        return
      }
      slots[index] = Slot(
        hash: UInt32(truncatingIfNeeded: hash >> 32),
        position: Int32(truncatingIfNeeded: position)
      )
    }
    self.slots = slots
    self.dictionary = nil
  }

  /// Looks at the `expected` position first, which takes less time if the name is there.
  @inline(__always)
  func position(of name: JSONKey, expected: Int) -> Int? {
    if expected < names.count, names[expected].hasSameRepresentation(as: name) { return expected }
    return position(of: name)
  }

  func position(of name: JSONKey) -> Int? {
    if let dictionary { return dictionary[name] }
    return position(of: name, hash: Self.hash(name))
  }

  @inline(__always)
  private func position(of name: JSONKey, hash: UInt64) -> Int? {
    var index = Int(truncatingIfNeeded: hash) & (slots.count - 1)
    while true {
      let slot = slots[index]
      guard slot.position >= 0 else { return nil }
      if slot.hash == UInt32(truncatingIfNeeded: hash >> 32), names[Int(slot.position)] == name {
        return Int(slot.position)
      }
      index = (index + 1) & (slots.count - 1)
    }
  }

  @inline(__always)
  private static func hash(_ name: JSONKey) -> UInt64 {
    var hash = QuickHash()
    hash.combine(name.rawValue)
    return hash.value
  }
}
