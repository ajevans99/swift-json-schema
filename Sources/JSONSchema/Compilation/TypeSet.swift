/// A set of the types that JSON Schema distinguishes.
struct TypeSet: OptionSet, Sendable {
  let rawValue: UInt8

  static let string = TypeSet(rawValue: 1 << 0)
  static let number = TypeSet(rawValue: 1 << 1)
  static let integer = TypeSet(rawValue: 1 << 2)
  static let object = TypeSet(rawValue: 1 << 3)
  static let array = TypeSet(rawValue: 1 << 4)
  static let boolean = TypeSet(rawValue: 1 << 5)
  static let null = TypeSet(rawValue: 1 << 6)

  static let all = TypeSet(rawValue: .max)

  @inline(__always)
  func contains(typeOf instance: JSONValue) -> Bool {
    switch instance {
    case .string: contains(.string)
    case .numberLiteral(let number):
      contains(.number) || contains(.integer) && number.isInteger
    case .object: contains(.object)
    case .array: contains(.array)
    case .boolean: contains(.boolean)
    case .null: contains(.null)
    }
  }
}

extension TypeSet {
  /// The type with a name, or none if there is no such type.
  init(named name: String) {
    // The first character and the length tell the names apart, so only one has to be compared.
    let (type, expected): (TypeSet, String) =
      switch name.utf8.first {
      case UInt8(ascii: "s"): (.string, "string")
      case UInt8(ascii: "i"): (.integer, "integer")
      case UInt8(ascii: "o"): (.object, "object")
      case UInt8(ascii: "a"): (.array, "array")
      case UInt8(ascii: "b"): (.boolean, "boolean")
      case UInt8(ascii: "n"): name.utf8.count == 4 ? (.null, "null") : (.number, "number")
      default: ([], name)
      }
    self = name == expected ? type : []
  }
}
