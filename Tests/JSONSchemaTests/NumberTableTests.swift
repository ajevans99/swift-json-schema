import Testing

@testable import JSONSchema

struct NumberTableTests {
  /// Instances decide about some of the numbers, so they could choose ones that collide.
  @Test func collisionsOnPurpose() {
    let numbers: ClosedRange<UInt64> = 1 ... 20_000
    // The product of these with the factor of the hash function is small, and the table only
    // looks at its upper half.
    let colliding = numbers.map { number in
      let key = number &* 0xF1DE_83E1_9937_733D
      return key ^ key >> 32
    }

    func fill(_ keys: [UInt64]) -> Duration {
      ContinuousClock()
        .measure {
          var table = NumberTable<Int>()
          for (index, key) in keys.enumerated() where table[key] == nil {
            table.set(index, for: key)
          }
          #expect(keys.indices.allSatisfy { table[keys[$0]] == $0 })
        }
    }
    #expect(fill(colliding) < fill(Array(numbers)) * 24)
  }
}
