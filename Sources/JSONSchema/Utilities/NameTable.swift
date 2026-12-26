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
      var name = name.rawValue
      let hash = name.withUTF8(Self.hash)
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
    if let position = name.rawValue.utf8.withContiguousStorageIfAvailable({
      self.position(of: name, hash: Self.hash($0))
    }) {
      return position
    }
    var spelling = name.rawValue
    return position(of: name, hash: spelling.withUTF8(Self.hash))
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
  private static func hash(_ name: UnsafeBufferPointer<UInt8>) -> UInt64 {
    var hash = UInt64(truncatingIfNeeded: name.count) &* 0x9E37_79B9_7F4A_7C15
    func combine(_ word: UInt64) {
      hash = (hash ^ word) &* 0xFF51_AFD7_ED55_8CCD
      hash ^= hash >> 32
    }

    // Words may overlap, so that there is no need to go through the last few characters.
    let characters = UnsafeRawBufferPointer(name)
    switch characters.count {
    case 8...:
      var offset = 0
      while offset + 8 <= characters.count {
        combine(characters.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
        offset += 8
      }
      if offset < characters.count {
        combine(characters.loadUnaligned(fromByteOffset: characters.count - 8, as: UInt64.self))
      }
    case 4...:
      let start = characters.loadUnaligned(fromByteOffset: 0, as: UInt32.self)
      let end = characters.loadUnaligned(fromByteOffset: characters.count - 4, as: UInt32.self)
      combine(UInt64(start) | UInt64(end) << 32)
    case 1...:
      let middle = characters[characters.count / 2]
      combine(
        UInt64(characters[0]) | UInt64(middle) << 8 | UInt64(characters[characters.count - 1]) << 16
      )
    default: break
    }
    return hash
  }
}
