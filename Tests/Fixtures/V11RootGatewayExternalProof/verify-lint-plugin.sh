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

# Both modes should surface reliability warnings without failing the command.
cat > "$fixture/Sources/Feature/Observation.swift" <<'SWIFT'
// Created by avdn-dev.
import Observation
import VISOR

@MainActor @Observable @ViewModel
final class Editor {
  final class State { var title = "" }
  enum Action { case refresh }
  func handle(_ action: Action) -> ActionCompletion { .completed }
  func readTitle() {
    withObservationTracking { _ = state.title } onChange: { }
  }
}
SWIFT
cat > "$fixture/Sources/Feature/SingleCompletion.swift" <<'SWIFT'
// Created by avdn-dev.
import VISOR

@MainActor
func join(_ work: ActionCompletion) -> ActionCompletion {
  ActionCompletion.all([work])
}
SWIFT

run_lint() {
  swift package --package-path "$fixture" visor-lint "$@"
}

if ! run_lint > "$workspace/default" 2>&1 ||
   ! grep -E 'Observation.swift:.*warning:.*\[manual-model-observation\]' "$workspace/default" >/dev/null ||
   grep -F '[redundant-action-completion]' "$workspace/default" >/dev/null; then
  cat "$workspace/default" >&2
  echo "Expected only the default VISOR warning." >&2
  exit 1
fi

if ! run_lint --idioms > "$workspace/idioms" 2>&1 ||
   ! grep -E 'Observation.swift:.*warning:.*\[manual-model-observation\]' "$workspace/idioms" >/dev/null ||
   ! grep -E 'SingleCompletion.swift:.*warning:.*\[redundant-action-completion\]' "$workspace/idioms" >/dev/null; then
  cat "$workspace/idioms" >&2
  echo "Expected both VISOR warnings with --idioms." >&2
  exit 1
fi

cat > "$fixture/Sources/Feature/TemporaryEffect.swift" <<'SWIFT'
// Created by avdn-dev.
import VISOR

@MainActor
func submit() { LatestEffect().run {} }

@MainActor
func invalidCapacity() { _ = SerialEffectQueue(capacity: 0) }
SWIFT
cat > "$fixture/Sources/Feature/EmptyPending.swift" <<'SWIFT'
// Created by avdn-dev.
import SwiftUI
import VISOR

@LazyViewModel(Editor.self)
struct EditorScreen: View {
  var pendingContent: some View { EmptyView() }
  var body: some View { Text(state.title) }
}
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

if run_lint > "$workspace/result" 2>&1; then
  cat "$workspace/result" >&2
  echo "Expected the plugin to check the consumer sources and tests." >&2
  exit 1
fi
if ! grep -E 'TemporaryEffect.swift:.*\[unretained-effect-owner\]' "$workspace/result" >/dev/null ||
   ! grep -E 'TemporaryEffect.swift:.*\[invalid-effect-capacity\]' "$workspace/result" >/dev/null ||
   ! grep -E 'EmptyPending.swift:7:.*error:.*\[empty-pending-content\]' "$workspace/result" >/dev/null ||
   ! grep -E 'FreshID.swift:.*\[unstable-modal-identity\]' "$workspace/result" >/dev/null; then
  cat "$workspace/result" >&2
  exit 1
fi

# Explicit relative paths must select only those inputs.
if ! run_lint Sources/Feature/StoredEffect.swift > "$workspace/clean" 2>&1 ||
   grep -E 'warning:|error:' "$workspace/clean" >/dev/null; then
  cat "$workspace/clean" >&2
  echo "Expected clean file to report zero findings." >&2
  exit 1
fi
if ! run_lint --idioms Sources/Feature/SingleCompletion.swift > "$workspace/selected" 2>&1 ||
   ! grep -F '[redundant-action-completion]' "$workspace/selected" >/dev/null ||
   grep -F '[manual-model-observation]' "$workspace/selected" >/dev/null; then
  cat "$workspace/selected" >&2
  echo "Expected --idioms to check only the selected file." >&2
  exit 1
fi
if run_lint --idioms --strict Sources/Feature/SingleCompletion.swift > "$workspace/strict" 2>&1; then
  cat "$workspace/strict" >&2
  echo "Expected --strict to fail on warnings." >&2
  exit 1
fi
if ! run_lint --list-rules --format json > "$workspace/rules" 2>&1 ||
   ! grep -F '"invalid-suppression"' "$workspace/rules" >/dev/null; then
  cat "$workspace/rules" >&2
  echo "Expected --list-rules --format json to list rules via the plugin." >&2
  exit 1
fi
