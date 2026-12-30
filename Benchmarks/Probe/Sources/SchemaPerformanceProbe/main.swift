import Foundation
import JSONSchema
import JSONSchemaBuilder

// A separate process per workload makes peak memory meaningful and avoids
// changing the package-benchmark allocation baselines just to add coverage.
enum Workload: String, Sendable {
  case flag, details, retained, typed, decision, compiledTyped, compiledDetails
  case construct, compiledConstruct
}

struct Measurement: Encodable {
  let workload: String
  let fixture: String
  let iterations: Int
  let workers: Int
  let schemaPreparationSeconds: Double
  let seconds: Double
  let verifiedResults: Int
  let rssBeforeBytes: Int?
  let rssRetainedBytes: Int?
  let rssAfterReleaseBytes: Int?
}

func seconds(_ duration: Duration) -> Double {
  Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
}

func residentBytes() -> Int? {
  // Linux current RSS, not peak. On macOS use Instruments or /usr/bin/time -l.
  #if os(Linux)
    guard let status = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8),
      let line = status.split(separator: "\n").first(where: { $0.hasPrefix("VmRSS:") }),
      let kib = line.split(whereSeparator: \.isWhitespace).dropFirst().first.flatMap({ Int($0) })
    else { return nil }
    return kib * 1024
  #else
    return nil
  #endif
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard (3 ... 4).contains(arguments.count), let workload = Workload(rawValue: arguments[0]),
  let iterations = Int(arguments[1]), iterations > 0,
  let workers = Int(arguments[2]), (1 ... 32).contains(workers),
  arguments.count == 3 || ["small", "references"].contains(arguments[3])
else {
  fatalError(
    "Usage: SchemaPerformanceProbe flag|details|retained|typed|decision|compiledTyped|compiledDetails|construct|compiledConstruct ITERATIONS WORKERS [small|references]"
  )
}
let fixture = arguments.count == 4 ? arguments[3] : "small"
let text =
  fixture == "references"
  ? #"""
  {"$defs":{"name":{"type":"string","minLength":2},"item":{"type":"integer"},"items":{"type":"array","items":{"$ref":"#/$defs/item"}}},"type":"object","properties":{"name":{"$ref":"#/$defs/name"},"items":{"$ref":"#/$defs/items"}},"required":["name","items"],"additionalProperties":false}
  """#
  : #"""
  {"type":"object","properties":{"name":{"type":"string","minLength":2},"items":{"type":"array","items":{"type":"integer"}}},"required":["name","items"],"additionalProperties":false}
  """#
let raw = try JSONValue.parse(text)
let good = try JSONValue.parse(#"{"name":"Ada","items":[1,2,3]}"#)
let bad = try JSONValue.parse(#"{"name":"x","items":[1,"bad",3]}"#)
let clock = ContinuousClock()
let prepare = clock.now
let schema =
  workload == .decision || workload == .compiledTyped || workload == .compiledDetails
    || workload == .construct || workload == .compiledConstruct
  ? nil
  : try Schema(
    rawSchema: raw,
    context: .init(dialect: .draft2020_12)
  )
let validator =
  workload == .decision || workload == .compiledDetails ? try Validator.compile(raw) : nil
let compiled = workload == .compiledTyped ? try JSONString().minLength(2).compile() : nil
let preparation = seconds(prepare.duration(to: clock.now))

// Warm once and assert both valid and invalid cases before timing. The details
// workload mirrors editors that always consume errors and annotations.
if let validator {
  precondition(validator.isValid(good))
  precondition(!validator.isValid(bad))
} else if let schema {
  precondition(schema.validate(good).isValid)
  precondition(!schema.validate(bad).isValid)
}
let before = residentBytes()
let start = clock.now

struct Batch: Sendable {
  var verified = 0
  var retained: [ValidationResult] = []
}
var aggregate = try await withThrowingTaskGroup(of: Batch.self) { group in
  for worker in 0 ..< workers {
    group.addTask {
      var batch = Batch()
      for index in stride(from: worker, to: iterations, by: workers) {
        let valid = index.isMultiple(of: 2)
        if workload == .construct {
          let prepared = try Schema(rawSchema: raw, context: .init(dialect: .draft2020_12))
          withExtendedLifetime(prepared) {}
        } else if workload == .compiledConstruct {
          let prepared = try Validator.compile(raw)
          withExtendedLifetime(prepared) {}
        } else if workload == .typed {
          let parsed = try JSONString().minLength(2).parseAndValidate(.string("Ada"))
          precondition(parsed == "Ada")
        } else if let compiled {
          let parsed = try compiled.parseAndValidate(.string("Ada"))
          precondition(parsed == "Ada")
        } else if let validator {
          if workload == .compiledDetails {
            let result = validator.validate(valid ? good : bad)
            let output = try result.renderedOutput(level: .verbose)
            precondition(output.object?["valid"] == .boolean(valid))
            precondition(valid || !(result.errors ?? []).isEmpty)
            _ = result.annotations?.count
          } else {
            precondition(validator.isValid(valid ? good : bad) == valid)
          }
        } else if let schema {
          let result = schema.validate(valid ? good : bad)
          precondition(result.isValid == valid)
          if workload == .details {
            let output = try result.renderedOutput(level: .verbose)
            precondition(output.object?["valid"] == .boolean(valid))
            precondition(valid || !(result.errors ?? []).isEmpty)
            _ = result.annotations?.count
          } else if workload == .retained {
            batch.retained.append(result)
          }
        }
        batch.verified += 1
      }
      return batch
    }
  }
  var combined = Batch()
  for try await batch in group {
    combined.verified += batch.verified
    combined.retained.append(contentsOf: batch.retained)
  }
  return combined
}
let elapsed = seconds(start.duration(to: clock.now))
let retained = residentBytes()
precondition(aggregate.verified == iterations)
if workload == .retained {
  precondition(aggregate.retained.count == iterations)
  // Read all retained results after measuring RSS with them still live.
  precondition(aggregate.retained.filter(\.isValid).count == (iterations / 2 + iterations % 2))
  aggregate.retained.removeAll(keepingCapacity: false)
}
let after = residentBytes()
let measurement = Measurement(
  workload: workload.rawValue,
  fixture: fixture,
  iterations: iterations,
  workers: workers,
  schemaPreparationSeconds: preparation,
  seconds: elapsed,
  verifiedResults: aggregate.verified,
  rssBeforeBytes: before,
  rssRetainedBytes: retained,
  rssAfterReleaseBytes: after
)
let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys]
print(String(decoding: try encoder.encode(measurement), as: UTF8.self))
