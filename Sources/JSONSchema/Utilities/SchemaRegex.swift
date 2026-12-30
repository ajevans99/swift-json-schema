package func compileSchemaRegex(_ pattern: String) throws -> Regex<AnyRegexOutput> {
  try Regex(escapingNestedCharacterClassOpeners(in: pattern))
    .matchingSemantics(.unicodeScalar)
    .asciiOnlyDigits()
    .asciiOnlyWordCharacters()
}

/// ECMAScript (without the Unicode-sets flag) treats an unescaped opening
/// bracket inside a character class as a literal. Swift Regex instead treats
/// it as a nested custom class. Escape only those opening brackets, preserving
/// the original byte sequence, including escapes and class boundaries.
private func escapingNestedCharacterClassOpeners(in pattern: String) -> String {
  let source = pattern.utf8
  var insideClass = false
  var escaped = false
  var rewritten: [UInt8]?
  var chunkStart = source.startIndex

  for index in source.indices {
    let byte = source[index]
    if escaped {
      escaped = false
      continue
    }
    switch byte {
    case UInt8(ascii: "\\"):
      escaped = true
    case UInt8(ascii: "["):
      if insideClass {
        if rewritten == nil { rewritten = [] }
        rewritten?.append(contentsOf: source[chunkStart ..< index])
        rewritten?.append(UInt8(ascii: "\\"))
        chunkStart = index
      } else {
        insideClass = true
      }
    case UInt8(ascii: "]"):
      insideClass = false
    default:
      break
    }
  }

  guard var rewritten else { return pattern }
  rewritten.append(contentsOf: source[chunkStart...])
  return String(decoding: rewritten, as: UTF8.self)
}
