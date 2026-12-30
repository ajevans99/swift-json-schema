// swift-tools-version: 6.1

import PackageDescription

let package = Package(
  name: "swift-json-schema-performance-probe",
  platforms: [.macOS(.v13)],
  dependencies: [
    .package(name: "swift-json-schema", path: "../..")
  ],
  targets: [
    .executableTarget(
      name: "SchemaPerformanceProbe",
      dependencies: [
        .product(name: "JSONSchema", package: "swift-json-schema"),
        .product(name: "JSONSchemaBuilder", package: "swift-json-schema"),
      ]
    )
  ],
  swiftLanguageModes: [.v6]
)
