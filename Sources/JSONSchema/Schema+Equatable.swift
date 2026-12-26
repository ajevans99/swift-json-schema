extension Schema {
  public static func == (lhs: Schema, rhs: Schema) -> Bool {
    switch (lhs.schema, rhs.schema) {
    case (let lhsBool as BooleanSchema, let rhsBool as BooleanSchema):
      return lhsBool.schemaValue == rhsBool.schemaValue
    case (let lhsObject as ObjectSchema, let rhsObject as ObjectSchema):
      return JSONValue.object(lhsObject.schemaValue) == JSONValue.object(rhsObject.schemaValue)
    default: return false
    }
  }
}
