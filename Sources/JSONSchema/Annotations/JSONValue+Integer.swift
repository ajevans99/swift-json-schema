import OrderedJSON

extension JSONValue {
  /// An exactly representable Swift integer, without changing the stored JSON value.
  package var exactInteger: Int? {
    integer
  }
}
