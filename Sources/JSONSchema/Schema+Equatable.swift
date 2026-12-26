extension Schema {
  public static func == (lhs: Schema, rhs: Schema) -> Bool {
    lhs.rawSchema == rhs.rawSchema
  }
}
