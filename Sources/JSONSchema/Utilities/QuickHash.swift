import OrderedCollections

/// Hashes values in a fraction of the time that a `Hasher` takes.
///
/// It isn't difficult to come up with values that have the same hash. Whoever looks something up
/// by it must limit the time spent on collisions.
struct QuickHash {
  private(set) var value: UInt64 = 0x9E37_79B9_7F4A_7C15

  @inline(__always)
  mutating func combine(_ word: UInt64) {
    // The upper half of the product matters. Strings often only differ in their last characters,
    // and the lower bits of the lower half don't depend on those.
    let product = (value ^ word).multipliedFullWidth(by: 0x9E37_79B9_7F4A_7C15)
    value = product.high ^ product.low
  }

  @inline(__always)
  mutating func combine(_ bytes: UnsafeBufferPointer<UInt8>) {
    combine(UInt64(truncatingIfNeeded: bytes.count))
    // Words may overlap, so that there is no need to go through the last few bytes.
    let bytes = UnsafeRawBufferPointer(bytes)
    switch bytes.count {
    case 8...:
      var offset = 0
      while offset + 8 <= bytes.count {
        combine(bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
        offset += 8
      }
      if offset < bytes.count {
        combine(bytes.loadUnaligned(fromByteOffset: bytes.count - 8, as: UInt64.self))
      }
    case 4...:
      let start = bytes.loadUnaligned(fromByteOffset: 0, as: UInt32.self)
      let end = bytes.loadUnaligned(fromByteOffset: bytes.count - 4, as: UInt32.self)
      combine(UInt64(start) | UInt64(end) << 32)
    case 1...:
      let middle = bytes[bytes.count / 2]
      combine(
        UInt64(bytes[0]) | UInt64(middle) << 8 | UInt64(bytes[bytes.count - 1]) << 16
      )
    default: break
    }
  }

  /// Combines the UTF-8 code units of a string.
  @inline(__always)
  mutating func combine(_ string: String) {
    let isContiguous: Void? = string.utf8.withContiguousStorageIfAvailable { combine($0) }
    if isContiguous == nil {
      var string = string
      string.withUTF8 { combine($0) }
    }
  }
}

extension JSONValue {
  /// A quick hash that is the same for equal values.
  package var quickHash: UInt64 {
    var hash = QuickHash()
    switch self {
    case .string(let string):
      hash.combine(string)
    case .numberLiteral(let number):
      hash.combine(number.quickHash)
    case .object(let members):
      // The order of the members doesn't matter for equality.
      var sum: UInt64 = 1
      for position in 0 ..< members.count {
        var member = QuickHash()
        member.combine(members.keys[position].rawValue)
        member.combine(members.values[position].quickHash)
        sum &+= member.value
      }
      hash.combine(sum)
    case .array(let elements):
      hash.combine(2)
      for index in elements.indices { hash.combine(elements[index].quickHash) }
    case .boolean(let value):
      hash.combine(value ? 3 : 4)
    case .null:
      hash.combine(5)
    }
    return hash.value
  }
}

extension [JSONValue] {
  /// Whether two of the elements are equal.
  var hasDuplicates: Bool {
    // Comparing a few elements with each other takes less time than hashing them.
    guard count > 8 else {
      return indices.dropFirst().contains { self[..<$0].contains(self[$0]) }
    }
    return hasDuplicatesByQuickHash ?? (Set(self).count < count)
  }

  /// Returns `nil` if there are too many collisions, which has to be on purpose.
  private var hasDuplicatesByQuickHash: Bool? {
    guard count <= Int32.max else { return nil }
    var capacity = 32
    while capacity < count * 2 { capacity *= 2 }

    typealias Slot = (hash: UInt32, index: Int32)
    return withUnsafeTemporaryAllocation(of: Slot.self, capacity: capacity) { slots -> Bool? in
      // Free places have no index.
      slots.initialize(repeating: (hash: 0, index: -1))
      var remainingProbes = count * 8
      for index in indices {
        let hash = self[index].quickHash
        let tag = UInt32(truncatingIfNeeded: hash >> 32)
        var slot = Int(truncatingIfNeeded: hash) & (capacity - 1)
        while slots[slot].index >= 0 {
          // Elements that are different after all may take long to compare.
          if slots[slot].hash == tag {
            if self[Int(slots[slot].index)] == self[index] { return true }
            remainingProbes -= 8
          }
          remainingProbes -= 1
          guard remainingProbes >= 0 else { return nil }
          slot = (slot + 1) & (capacity - 1)
        }
        slots[slot] = (hash: tag, index: Int32(index))
      }
      return false
    }
  }
}
