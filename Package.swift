// swift-tools-version: 6.4

import CompilerPluginSupport
import PackageDescription

let package = Package(
  name: "VISOR",
  platforms: [
    .macOS(.v14),
    .iOS(.v17),
    .tvOS(.v17),
    .watchOS(.v10),
    .macCatalyst(.v17),
    .visionOS(.v2),
  ],
  products: [
    .executable(name: "visor-lint", targets: ["visor-lint"]),
    .plugin(name: "VISORLintPlugin", targets: ["VISORLintPlugin"]),
    .library(
      name: "VISORObservation",
      targets: ["VISORObservation"],
    ),
    .library(
      name: "VISOR",
      targets: ["VISOR"],
    ),
    .library(
      name: "VISORTesting",
      targets: ["VISORTesting"],
    ),
    .library(
      name: "VISORTestDoubles",
      targets: ["VISORTestDoubles"],
    ),
  ],
  dependencies: [
    .package(url: "https://github.com/airbnb/swift", exact: "1.2.0"),
    .package(url: "https://github.com/swiftlang/swift-syntax.git", from: "604.0.0"),
    .package(url: "https://github.com/swiftlang/swift-docc-plugin", from: "1.4.3"),
  ],
  targets: [
    .target(
      name: "VISORComponentSyntax",
      dependencies: [.product(name: "SwiftSyntax", package: "swift-syntax")],
    ),
    .target(
      name: "VISORLintRules",
      dependencies: [
        "VISORComponentSyntax",
        .product(name: "SwiftParser", package: "swift-syntax"),
        .product(name: "SwiftSyntax", package: "swift-syntax"),
      ],
    ),
    // Swift Build resolves the command tool by its product name at the package root.
    .executableTarget(name: "visor-lint", dependencies: ["VISORLintRules"], path: "Sources/VISORLint"),
    .plugin(
      name: "VISORLintPlugin",
      capability: .command(intent: .custom(verb: "visor-lint", description: "Check VISOR source usage")),
      dependencies: ["visor-lint"],
    ),
    .testTarget(name: "VISORLintTests", dependencies: ["VISORLintRules"]),
    .target(
      name: "VISORObservation",
      dependencies: ["VISORMacros"],
    ),

    .macro(
      name: "VISORMacros",
      dependencies: [
        "VISORComponentSyntax",
        .product(name: "SwiftBasicFormat", package: "swift-syntax"),
        .product(name: "SwiftDiagnostics", package: "swift-syntax"),
        .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
        .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
      ],
    ),

    .target(
      name: "VISOR",
      dependencies: [
        "VISORObservation",
        "VISORMacros",
      ],
    ),

    .target(
      name: "VISORTesting",
      dependencies: ["VISOR", "VISORObservation"],
    ),

    .target(
      name: "VISORTestDoubles",
      dependencies: ["VISORMacros"],
    ),

    .testTarget(
      name: "VISORTests",
      dependencies: ["VISOR", "VISORObservation", "VISORTesting"],
    ),

    .testTarget(
      name: "VISORObservationTests",
      dependencies: ["VISORObservation", "VISORTesting"],
    ),

    .testTarget(
      name: "VISORTestingTests",
      dependencies: ["VISOR", "VISORObservation", "VISORTesting"],
    ),

    .testTarget(
      name: "VISORTestDoublesTests",
      dependencies: ["VISORObservation", "VISORTestDoubles"],
      swiftSettings: [.enableUpcomingFeature("NonisolatedNonsendingByDefault")],
    ),

    .testTarget(
      name: "VISORMacroTests",
      dependencies: [
        "VISORMacros",
        .product(name: "SwiftSyntaxMacrosTestSupport", package: "swift-syntax"),
      ],
    ),
  ],
)
