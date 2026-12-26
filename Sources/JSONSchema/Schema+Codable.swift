import Foundation

extension Schema: Codable {
  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()

    do {
      let rawSchema: JSONValue
      if let bool = try? container.decode(Bool.self) {
        rawSchema = .boolean(bool)
      } else {
        let schemaValue = try ObjectSchema.decodeSchemaValue(from: decoder)
        rawSchema = .object(.init(uniqueKeysWithValues: schemaValue))
      }
      try self.init(rawSchema: rawSchema, context: Context(dialect: .draft2020_12))
    } catch {
      throw DecodingError.dataCorruptedError(
        in: container,
        debugDescription: "Expected either a boolean or an object representing a schema."
      )
    }
  }
  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()

    switch schema {
    case let boolSchema as BooleanSchema: try container.encode(boolSchema)
    case let objectSchema as ObjectSchema: try container.encode(objectSchema)
    default:
      throw EncodingError.invalidValue(
        schema,
        .init(
          codingPath: [],
          debugDescription: "Expected either a boolean or an object representing a schema."
        )
      )
    }
  }
}

extension BooleanSchema: Encodable {
  package func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(schemaValue)
  }
}

extension ObjectSchema: Encodable {
  fileprivate static func decodeSchemaValue(from decoder: any Decoder) throws -> JSONValue.Object {
    let container = try decoder.container(keyedBy: DynamicCodingKey.self)

    var schemaValue = JSONValue.Object()

    let dialect = Dialect.draft2020_12

    for keywordType in dialect.keywordTable.types {
      let key = keywordType.name
      let keyValue = DynamicCodingKey(stringValue: key)!

      if let value = try? container.decode(JSONValue.self, forKey: keyValue) {
        schemaValue[key] = value
      } else if container.contains(keyValue) {
        // Handle the case where the value is explicitly null
        schemaValue[key] = .null
      }
    }

    return schemaValue
  }

  package func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: DynamicCodingKey.self)
    for keyword in keywords {
      let key = DynamicCodingKey(stringValue: type(of: keyword).name)!
      try container.encode(keyword.value, forKey: key)
    }
  }
}

struct DynamicCodingKey: CodingKey {
  var stringValue: String
  var intValue: Int? { nil }

  init?(stringValue: String) { self.stringValue = stringValue }

  init?(intValue: Int) { return nil }
}
