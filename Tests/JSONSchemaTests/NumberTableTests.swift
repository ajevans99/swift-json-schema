import Testing

@testable import JSONSchema

struct NumberTableTests {
  /// Instances decide about some of the numbers, so they could choose ones that collide.
  @Test func collisionsOnPurpose() {
    let numbers: ClosedRange<UInt64> = 1 ... 20_000
    // The products of these with the usual factor are the numbers, which are the same in the bits
    // that the table goes by.
    let colliding = numbers.map { $0 &* 0xF1DE_83E1_9937_733D }

    func timeToFill(_ keys: [UInt64]) -> Duration {
      // Each table chooses another factor, and few of them aren't good ones either.
      (0 ..< 3)
        .map { _ in
          ContinuousClock()
            .measure {
              var table = NumberTable<Int>()
              for (index, key) in keys.enumerated() where table[key] == nil {
                table.set(index, for: key)
              }
              #expect(keys.indices.allSatisfy { table[keys[$0]] == $0 })
            }
        }
        .min()!
    }
    #expect(timeToFill(colliding) < timeToFill(Array(numbers)) * 24)
  }
}
