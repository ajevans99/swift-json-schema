extension Array where Element: AnyObject {
  /// Calls `body` with an element without retaining it, unlike a subscript or a loop.
  ///
  /// Threads that share a schema compete for the reference counts of its parts, so evaluations
  /// don't touch them. The array must not change until `body` returns, and something else has to
  /// keep it alive.
  @inline(__always)
  func withBorrowedElement<Result>(at index: Int, _ body: (Element) -> Result) -> Result {
    precondition(indices.contains(index))
    let element = withUnsafeBytes {
      $0.load(
        fromByteOffset: index * MemoryLayout<Element>.stride,
        as: Unmanaged<Element>.self
      )
    }
    return element._withUnsafeGuaranteedRef(body)
  }
}
