import Foundation

extension Schema: Codable {
  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()

    do {
      let rawSchema: JSONValue
      if let bool = try? container.decode(Bool.self) {
        rawSchema = .boolean(bool)
      } else {
        let schemaValue = try Self.decodeSchemaValue(from: decoder)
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
    if schema.isBoolean {
      try rawSchema.encode(to: encoder)
      return
    }
    var container = encoder.container(keyedBy: DynamicCodingKey.self)
    try schema.forEachSerializedKeyword { name, value in
      try container.encode(value, forKey: DynamicCodingKey(stringValue: name)!)
    }
  }

  private static func decodeSchemaValue(from decoder: any Decoder) throws -> JSONValue.Object {
    let container = try decoder.container(keyedBy: DynamicCodingKey.self)

    var schemaValue = JSONValue.Object()

    let schemaKey = DynamicCodingKey(stringValue: Keywords.SchemaKeyword.name)!
    let dialect =
      (try? container.decodeIfPresent(String.self, forKey: schemaKey)).flatMap(Dialect.init(uri:))
      ?? .draft2020_12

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
}

struct DynamicCodingKey: CodingKey {
  var stringValue: String
  var intValue: Int? { nil }

  init?(stringValue: String) { self.stringValue = stringValue }

  init?(intValue: Int) { return nil }
}
