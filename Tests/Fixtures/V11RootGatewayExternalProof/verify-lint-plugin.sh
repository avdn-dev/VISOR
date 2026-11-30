#!/bin/sh
# Created by avdn-dev.
set -eu

repository=$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)
workspace=$(mktemp -d)
trap 'rm -rf -- "$workspace"' EXIT
fixture="$workspace/Consumer"
mkdir -p "$fixture/Sources/Feature" "$fixture/Tests/FeatureTests"
ln -s "$repository" "$workspace/VISOR"

cat > "$fixture/Package.swift" <<'SWIFT'
// swift-tools-version: 6.2
// Created by avdn-dev.
import PackageDescription

let package = Package(
  name: "Consumer",
  platforms: [.macOS(.v14)],
  dependencies: [.package(path: "../VISOR")],
  targets: [
    .target(name: "Feature", dependencies: [.product(name: "VISOR", package: "VISOR")]),
    .testTarget(name: "FeatureTests", dependencies: ["Feature", .product(name: "VISOR", package: "VISOR")])
  ]
)
SWIFT
cat > "$fixture/Sources/Feature/StoredEffect.swift" <<'SWIFT'
// Created by avdn-dev.
import VISOR

@MainActor
final class Feature {
  let effect = LatestEffect()
  func load() { effect.run {} }
}
SWIFT
cat > "$fixture/Tests/FeatureTests/Smoke.swift" <<'SWIFT'
// Created by avdn-dev.
import Feature
import Testing
SWIFT

swift package --package-path "$fixture" visor-lint

cat > "$fixture/Sources/Feature/TemporaryEffect.swift" <<'SWIFT'
// Created by avdn-dev.
import VISOR

@MainActor
func submit() { LatestEffect().run {} }
SWIFT
cat > "$fixture/Tests/FeatureTests/FreshID.swift" <<'SWIFT'
// Created by avdn-dev.
import Foundation
import VISOR

enum Modal: SheetDestination {
  case example
  var id: UUID { UUID() }
}
SWIFT

if swift package --package-path "$fixture" visor-lint > "$workspace/result" 2>&1; then
  cat "$workspace/result" >&2
  echo "Expected the plugin to check the consumer sources and tests." >&2
  exit 1
fi
if ! grep -E 'TemporaryEffect.swift:.*\[temporary-effect-owner\]' "$workspace/result" >/dev/null ||
   ! grep -E 'FreshID.swift:.*\[unstable-modal-identity\]' "$workspace/result" >/dev/null; then
  cat "$workspace/result" >&2
  exit 1
fi

# Explicit relative paths must select only those inputs.
swift package --package-path "$fixture" visor-lint Sources/Feature/StoredEffect.swift
