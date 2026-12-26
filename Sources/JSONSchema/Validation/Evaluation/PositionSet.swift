/// A set of member positions in an object, or of element indices in an array.
///
/// Evaluations make and copy sets all the time, so a set doesn't own any memory. The words for
/// positions from 64 up, which few instances have, are in a ``PositionStorage`` that all sets of an
/// evaluation share.
struct PositionSet: Sendable {
  /// Positions 0 to 63.
  fileprivate var low: UInt64 = 0
  /// Where the words for the other positions are.
  fileprivate var firstWord: Int32 = 0
  fileprivate var wordCount: Int32 = 0

  /// Adds one of the `total` positions. This must not be used after copying the set.
  @inline(__always)
  mutating func insert(_ position: Int, of total: Int, in storage: inout PositionStorage) {
    if position < 64 {
      low |= 1 &<< UInt64(position)
    } else {
      storage.insert(position - 64, of: total - 64, into: &self)
    }
  }

  mutating func insert(allBelow count: Int, in storage: inout PositionStorage) {
    low |= count < 64 ? 1 &<< UInt64(count) &- 1 : .max
    if count > 64 { storage.insert(allBelow: count - 64, into: &self) }
  }

  @inline(__always)
  mutating func formUnion(_ other: PositionSet, in storage: inout PositionStorage) {
    low |= other.low
    if other.wordCount > 0 { storage.unite(&self, with: other) }
  }

  @inline(__always)
  func contains(_ position: Int, in storage: PositionStorage) -> Bool {
    position < 64
      ? low >> UInt64(position) & 1 == 1 : storage.contains(position - 64, in: self)
  }
}

/// The parts of position sets that don't fit into them.
///
/// Sets that have been copied share their words, so those never change. Everything that was added
/// after some point can be dropped at once.
struct PositionStorage: Sendable {
  private var words: ContiguousArray<UInt64> = []

  var count: Int { words.count }

  @inline(__always)
  mutating func removeAll(from count: Int) {
    if words.count > count { words.removeLast(words.count - count) }
  }

  fileprivate mutating func insert(_ position: Int, of total: Int, into set: inout PositionSet) {
    if set.wordCount == 0 {
      append(ContiguousArray(repeating: 0, count: (total + 63) / 64), as: &set)
    }
    words[Int(set.firstWord) + position / 64] |= 1 &<< UInt64(position % 64)
  }

  fileprivate mutating func insert(allBelow count: Int, into set: inout PositionSet) {
    var all = ContiguousArray(repeating: UInt64.max, count: (count + 63) / 64)
    if count % 64 > 0 { all[all.count - 1] = 1 &<< UInt64(count % 64) &- 1 }
    append(unite(all, with: words(of: set)), as: &set)
  }

  fileprivate mutating func unite(_ set: inout PositionSet, with other: PositionSet) {
    if set.wordCount == 0 {
      set.firstWord = other.firstWord
      set.wordCount = other.wordCount
    } else {
      append(unite(words(of: set), with: words(of: other)), as: &set)
    }
  }

  fileprivate func contains(_ position: Int, in set: PositionSet) -> Bool {
    position / 64 < set.wordCount
      && words[Int(set.firstWord) + position / 64] >> UInt64(position % 64) & 1 == 1
  }

  private func words(of set: PositionSet) -> ContiguousArray<UInt64> {
    ContiguousArray(words[Int(set.firstWord)...].prefix(Int(set.wordCount)))
  }

  private func unite(
    _ first: ContiguousArray<UInt64>,
    with second: ContiguousArray<UInt64>
  ) -> ContiguousArray<UInt64> {
    guard first.count >= second.count else { return unite(second, with: first) }
    var result = first
    for index in second.indices { result[index] |= second[index] }
    return result
  }

  private mutating func append(_ words: ContiguousArray<UInt64>, as set: inout PositionSet) {
    set.firstWord = Int32(self.words.count)
    set.wordCount = Int32(words.count)
    self.words.append(contentsOf: words)
  }
}
