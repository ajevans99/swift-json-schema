// swift-tools-version: 6.1

import PackageDescription

// Optional manual timing probe; intentionally independent of the canonical
// package-benchmark discovery and allocation baseline workflow.
let package = Package(
  name: "ValidatorDiagnosticsProbe",
  platforms: [.macOS(.v13)],
  dependencies: [.package(name: "swift-json-schema", path: "../..")],
  targets: [
    .executableTarget(
      name: "ValidatorDiagnosticsProbe",
      dependencies: [.product(name: "JSONSchema", package: "swift-json-schema")]
    )
  ]
)
