/// A set of member positions in an object, or of element indices in an array.
struct PositionSet: Sendable {
  /// Positions 0 to 63, which covers nearly every object without allocating.
  private var low: UInt64 = 0
  /// Positions from 64 up.
  private var high: ContiguousArray<UInt64>?

  @inline(__always)
  mutating func insert(_ position: Int) {
    if position < 64 {
      low |= 1 &<< UInt64(position)
    } else {
      insertHigh(position - 64)
    }
  }

  private mutating func insertHigh(_ position: Int) {
    var words = high ?? []
    high = nil
    while words.count <= position / 64 { words.append(0) }
    words[position / 64] |= 1 &<< UInt64(position % 64)
    high = words
  }

  mutating func insert(allBelow count: Int) {
    low |= count < 64 ? 1 &<< UInt64(count) &- 1 : .max
    if count > 64 {
      for position in 64 ..< count { insert(position) }
    }
  }

  @inline(__always)
  func contains(_ position: Int) -> Bool {
    if position < 64 { return low >> UInt64(position) & 1 == 1 }
    guard let high, (position - 64) / 64 < high.count else { return false }
    return high[(position - 64) / 64] >> UInt64(position % 64) & 1 == 1
  }

  mutating func formUnion(_ other: PositionSet) {
    low |= other.low
    guard let others = other.high else { return }
    for (index, word) in others.enumerated() {
      for bit in 0 ..< 64 where word >> UInt64(bit) & 1 == 1 {
        insertHigh(index * 64 + bit)
      }
    }
  }
}
