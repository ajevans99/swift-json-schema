import Dispatch
import Foundation
import JSONSchema

let args = CommandLine.arguments
guard args.count == 5, let n = Int(args[3]), n > 0 else {
  fatalError("Usage: RepresentationProbe MODE FIXTURE POSITIVE_ITERATION_COUNT FIXTURE_DIRECTORY")
}
let mode = args[1], fixture = args[2]
let dir = URL(fileURLWithPath: args[4])
func read(_ suffix: String) throws -> JSONValue {
  try JSONValue.parse(
    String(contentsOf: dir.appendingPathComponent(fixture + suffix), encoding: .utf8)
  )
}
let raw = try read(".schema.json")
let valid = try read(".instance.json")
let invalid = try read(".invalid.instance.json")
func schema() throws -> Schema {
  try Schema(rawSchema: raw, context: .init(dialect: .draft2020_12))
}
let prepared = try schema()
let compiled = try Validator.compile(raw)
let good = prepared.validate(valid), bad = prepared.validate(invalid)
precondition(good.isValid && !bad.isValid && good.isEvaluationComplete && bad.isEvaluationComplete)
precondition(compiled.isValid(valid) && !compiled.isValid(invalid))
var checksum = 0
var results: [ValidationResult] = []
let start = DispatchTime.now().uptimeNanoseconds
for i in 0 ..< n {
  let input = i % 2 == 0 ? valid : invalid
  switch mode {
  case "construct":
    let s = try schema()
    withExtendedLifetime(s) {}
    checksum += 1
  case "compiledConstruct":
    let s = try Validator.compile(raw)
    withExtendedLifetime(s) {}
    checksum += 1
  case "reuse", "retained":
    let r = prepared.validate(input)
    precondition(r.isValid == (i % 2 == 0))
    checksum += (r.errors?.count ?? 0) + (r.annotations?.count ?? 0) + (r.isValid ? 1 : 0)
    if mode == "retained" { results.append(r) }
  case "decision":
    let r = compiled.isValid(input)
    precondition(r == (i % 2 == 0))
    checksum += r ? 1 : 0
  default: fatalError("unexpected mode")
  }
}
let elapsed = DispatchTime.now().uptimeNanoseconds - start
withExtendedLifetime(results) {
  print(
    "mode=\(mode) fixture=\(fixture) iterations=\(n) elapsed_ns=\(elapsed) checksum=\(checksum) retained=\(results.count) validAnnotations=\(good.annotations?.count ?? 0) invalidErrors=\(bad.errors?.count ?? 0)"
  )
}
