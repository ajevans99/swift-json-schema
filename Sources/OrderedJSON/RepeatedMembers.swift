import Foundation
import OrderedCollections

/// Recognizes object keys that already appeared in the document.
///
/// Records in an array repeat the same few keys, usually in the same order. Handing out the first
/// occurrence's `JSONKey` again saves scanning and validating the key, and allocating it if it
/// is longer than 15 bytes. It also makes equal keys identical in memory, which
/// ``ObjectShapes`` relies on to recognize equal objects quickly.
struct KeyCache: ~Copyable {
  private struct Entry {
    let key: JSONKey
    /// Where the key's bytes, which are free of escapes, first appeared in the input.
    let offset: Int
    let length: Int32
    /// The entry of the key that most recently followed this one.
    var next: Int32
  }

  private static let capacity = 512
  /// Twice the capacity, so that probing stays short.
  private static let slotCount = 1024
  /// Comparing a key with more others takes longer than creating it again.
  private static let probeLimit = 8

  private let bytes: UnsafeBufferPointer<UInt8>
  private var entries: UnsafeMutablePointer<Entry>?
  private var count = 0
  /// The entry of the last key, or of the first one before there is any.
  private var previous = 0
  /// Open-addressing hash table of positions in `entries`, or -1.
  private var slots: UnsafeMutablePointer<Int16>?

  init(bytes: UnsafeBufferPointer<UInt8>) {
    self.bytes = bytes
  }

  deinit {
    entries?.deinitialize(count: count)
    entries?.deallocate()
    slots?.deallocate()
  }

  /// The key that starts at `start`, if it is the one that followed the previous key last time,
  /// and the position of its closing quote.
  @inline(__always)
  mutating func predictedKey(at start: Int) -> (key: JSONKey, end: Int)? {
    guard let entries, count > 0 else { return nil }
    let candidate = Int(entries[previous].next)
    let length = Int(entries[candidate].length)
    // The closing quote is compared too, so a longer key doesn't match.
    guard start + length < bytes.count,
      isEqual(start, entries[candidate].offset, count: length + 1)
    else { return nil }
    previous = candidate
    return (entries[candidate].key, start + length)
  }

  /// The key made of the `length` bytes at `start`, which must be well formed and free of escapes.
  mutating func key(at start: Int, length: Int) -> JSONKey {
    let entries = entries ?? .allocate(capacity: Self.capacity)
    let slots = slots ?? .allocate(capacity: Self.slotCount)
    self.entries = entries
    self.slots = slots
    if count == Self.capacity {
      // The document has many different keys. Make room for the ones that follow.
      entries.deinitialize(count: count)
      count = 0
      previous = 0
    }
    if count == 0 {
      slots.initialize(repeating: -1, count: Self.slotCount)
    }

    var slot = hash(at: start, count: length) % Self.slotCount
    var probeCount = 0
    while slots[slot] >= 0 {
      guard probeCount < Self.probeLimit else { return makeKey(at: start, length: length) }
      probeCount += 1
      let candidate = Int(slots[slot])
      if entries[candidate].length == length,
        isEqual(start, entries[candidate].offset, count: length)
      {
        entries[previous].next = Int32(candidate)
        previous = candidate
        return entries[candidate].key
      }
      slot = (slot + 1) % Self.slotCount
    }

    let key = makeKey(at: start, length: length)
    if let length = Int32(exactly: length) {
      (entries + count).initialize(to: Entry(key: key, offset: start, length: length, next: 0))
      slots[slot] = Int16(count)
      entries[previous].next = Int32(count)
      previous = count
      count += 1
    }
    return key
  }

  private func makeKey(at start: Int, length: Int) -> JSONKey {
    let characters = UnsafeBufferPointer(rebasing: bytes[start ..< start + length])
    return JSONKey(String(decoding: characters, as: UTF8.self))
  }

  /// Compares `count` bytes at two positions, of which `earlier` comes first in the input.
  @inline(__always)
  private func isEqual(_ position: Int, _ earlier: Int, count: Int) -> Bool {
    let base = UnsafeRawPointer(bytes.baseAddress.unsafelyUnwrapped)
    func word(_ offset: Int) -> UInt64 {
      UInt64(littleEndian: (base + offset).loadUnaligned(as: UInt64.self))
    }
    if count > 16 || position + 8 > bytes.count {
      return memcmp(base + position, base + earlier, count) == 0
    }
    if count < 8 {
      return (word(position) ^ word(earlier)) &<< UInt64((8 - count) * 8) == 0
    }
    // The two words overlap unless there are 16 bytes.
    return word(position) == word(earlier)
      && word(position + count - 8) == word(earlier + count - 8)
  }

  /// Hashes the first, middle, and last eight bytes, which is enough to tell most keys apart.
  private func hash(at start: Int, count: Int) -> Int {
    let key = UnsafeRawPointer(bytes.baseAddress.unsafelyUnwrapped) + start
    var first: UInt64 = 0
    var last: UInt64 = 0
    if count >= 8 {
      first = key.loadUnaligned(as: UInt64.self)
      last = key.loadUnaligned(fromByteOffset: count - 8, as: UInt64.self)
      if count > 16 {
        let middle = key.loadUnaligned(fromByteOffset: count / 2 - 4, as: UInt64.self)
        first ^= middle &* 0xC2B2_AE3D_27D4_EB4F
      }
    } else {
      for offset in 0 ..< count {
        first = first << 8 | UInt64(key.load(fromByteOffset: offset, as: UInt8.self))
      }
    }
    // The upper half of the product matters. Keys often only differ in their last characters, and
    // the lower bits of the lower half don't depend on those.
    let product = (first ^ UInt64(truncatingIfNeeded: count))
      .multipliedFullWidth(by: last ^ 0x9E37_79B9_7F4A_7C15)
    return Int((product.high ^ product.low) & 0xFFFF)
  }
}

/// Shares the key storage, including its hash table, between objects with the same keys in the
/// same order.
struct ObjectShapes: ~Copyable {
  private struct Shape {
    var hash: UInt64 = 0
    /// An object with the right keys, once the shape has been seen twice.
    var template: OrderedDictionary<JSONKey, Void>?
    /// The keys of `template`.
    var keys: [JSONKey] = []
  }

  private static let capacity = 64
  /// How many places a shape can be in. Direct mapping would let two shapes that alternate, such
  /// as a record and the object nested in it, keep evicting each other.
  private static let probeCount = 4
  /// Hash table of shapes; a hash of zero marks a free place.
  private var shapes: UnsafeMutablePointer<Shape>?

  init() {}

  deinit {
    shapes?.deinitialize(count: Self.capacity)
    shapes?.deallocate()
  }

  /// Moves `count` keys and values into a new object. When a key repeats, the last occurrence
  /// wins on position too.
  mutating func makeObject(
    keys: UnsafeMutablePointer<JSONKey>,
    values: UnsafeMutablePointer<JSONValue>,
    count: Int
  ) -> JSONValue.Object {
    let shapes = shapes ?? .allocate(capacity: Self.capacity)
    if self.shapes == nil {
      self.shapes = shapes
      shapes.initialize(repeating: Shape(), count: Self.capacity)
    }

    let hash = Self.hash(keys, count: count)
    let home = Int(hash >> 48)
    var shape = shapes + home % Self.capacity
    for probe in 0 ..< Self.probeCount {
      let candidate = shapes + (home + probe) % Self.capacity
      if candidate.pointee.hash == hash || candidate.pointee.hash == 0 {
        shape = candidate
        break
      }
    }
    guard shape.pointee.hash == hash else {
      shape.pointee = Shape(hash: hash)
      return Self.makeUniqueObject(keys: keys, values: values, count: count)
    }

    if shape.pointee.keys.count == count,
      shape.pointee.keys.withUnsafeBytes({ memcmp($0.baseAddress!, keys, $0.count) == 0 })
    {
      keys.deinitialize(count: count)
      var next = values
      return shape.pointee.template.unsafelyUnwrapped.mapValues { _ in
        defer { next += 1 }
        return next.move()
      }
    }

    let object = Self.makeUniqueObject(keys: keys, values: values, count: count)
    if object.count == count {
      shape.pointee.template = object.mapValues { _ in }
      shape.pointee.keys = object.keys.elements
    }
    return object
  }

  /// Moves `count` keys and values into a new object that shares nothing.
  static func makeUniqueObject(
    keys: UnsafeMutablePointer<JSONKey>,
    values: UnsafeMutablePointer<JSONValue>,
    count: Int
  ) -> JSONValue.Object {
    var object = JSONValue.Object(minimumCapacity: count)
    for offset in 0 ..< count {
      let key = (keys + offset).move()
      let value = (values + offset).move()
      if object.updateValue(value, forKey: key) != nil {
        object.removeValue(forKey: key)
        object[key] = value
      }
    }
    return object
  }

  /// Hashes how the first, middle and last key are stored. That is enough to tell most shapes
  /// apart, and the comparison covers every key.
  private static func hash(_ keys: UnsafeMutablePointer<JSONKey>, count: Int) -> UInt64 {
    var hash = UInt64(truncatingIfNeeded: count)
    func combine(_ key: UnsafeMutablePointer<JSONKey>) {
      let words = UnsafeRawPointer(key).assumingMemoryBound(to: UInt.self)
      for word in 0 ..< MemoryLayout<JSONKey>.size / MemoryLayout<UInt>.size {
        hash = (hash ^ UInt64(words[word])) &* 0x9E37_79B9_7F4A_7C15
        hash ^= hash >> 29
      }
    }
    combine(keys)
    combine(keys + count / 2)
    combine(keys + count - 1)
    // Zero marks a free place.
    return hash | 1
  }
}
