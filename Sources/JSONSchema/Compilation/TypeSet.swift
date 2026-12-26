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
  init(_ types: [JSONType]) {
    self = types.reduce(into: []) { result, type in
      switch type {
      case .string: result.insert(.string)
      case .number: result.insert(.number)
      case .integer: result.insert(.integer)
      case .object: result.insert(.object)
      case .array: result.insert(.array)
      case .boolean: result.insert(.boolean)
      case .null: result.insert(.null)
      }
    }
  }
}
