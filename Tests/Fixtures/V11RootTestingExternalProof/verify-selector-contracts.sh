#!/bin/sh

set -eu

proof_directory=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
configuration=${VISOR_BUILD_CONFIGURATION:-debug}

case "$configuration" in
  debug)
    scratch_path="$proof_directory/.build"
    ;;
  release)
    scratch_path="$proof_directory/.build/release-scratch"
    ;;
  *)
    echo "Unsupported VISOR_BUILD_CONFIGURATION: $configuration" >&2
    exit 2
    ;;
esac

swift build \
  --package-path "$proof_directory" \
  --scratch-path "$scratch_path" \
  --disable-build-manifest-caching \
  -c "$configuration" \
  --target RootTestingSelectorProbe

# One whole-module compiler process type-checks the negative probes against the
# prebuilt modules above without recompiling dependencies via -Xswiftc.
bin_path=$(swift build --package-path "$proof_directory" --scratch-path "$scratch_path" -c "$configuration" --show-bin-path)
probe_module_cache="$bin_path/visor-probe-module-cache"
mkdir -p "$probe_module_cache"

if [ -d "$bin_path/Modules" ]; then
  modules_path=$bin_path/Modules
else
  modules_path=$bin_path
fi

if [ -x "$bin_path/VISORMacros-tool" ]; then
  macro_plugin=$bin_path/VISORMacros-tool
else
  macro_plugin=$bin_path/VISORMacros
fi

if [ -x "$bin_path/VISORObservationMacros-tool" ]; then
  observation_macro_plugin=$bin_path/VISORObservationMacros-tool
else
  observation_macro_plugin=$bin_path/VISORObservationMacros
fi

developer_dir=$(xcode-select -p)
platform_dir="$developer_dir/Platforms/MacOSX.platform/Developer"
swiftc_path=$(xcrun --find swiftc)
toolchain_dir=$(CDPATH= cd -- "$(dirname -- "$swiftc_path")/../.." && pwd)

typecheck_probe() {
  if [ "$configuration" = "debug" ]; then
    set -- -D DEBUG "$@"
  fi

  xcrun swiftc \
    -typecheck \
    -whole-module-optimization \
    -module-name RootTestingSelectorProbe \
    -swift-version 6 \
    -parse-as-library \
    -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path "$probe_module_cache" \
    -D SWIFT_PACKAGE \
    -I "$modules_path" \
    -I "$platform_dir/usr/lib" \
    -F "$platform_dir/Library/Frameworks" \
    -plugin-path "$toolchain_dir/usr/lib/swift/host/plugins/testing" \
    -load-plugin-executable "$macro_plugin#VISORMacros" \
    -load-plugin-executable "$observation_macro_plugin#VISORObservationMacros" \
    "$@" \
    "$proof_directory/Sources/RootTestingSelectorProbe"/*.swift
}

if ! baseline_output=$(typecheck_probe 2>&1); then
  echo "The RootTestingSelectorProbe baseline must compile while no probe is enabled:" >&2
  echo "$baseline_output" >&2
  exit 1
fi

set +e
probe_output=$(typecheck_probe \
  -DVISOR_PROBE_INTERNAL_SELECTOR \
  -DVISOR_PROBE_FILEPRIVATE_SELECTOR \
  -DVISOR_PROBE_PRIVATE_SELECTOR \
  -DVISOR_PROBE_COMPUTED_SELECTOR \
  -DVISOR_PROBE_BOUND_PROJECTION_SELECTOR \
  -DVISOR_PROBE_NESTED_SELECTOR \
  -DVISOR_PROBE_PROJECTING_OVERLOAD 2>&1)
status=$?
set -e

if [ "$status" -eq 0 ]; then
  echo "Expected selector contract probes to be rejected, but the target compiled." >&2
  exit 1
fi

verify_diagnostic() {
  description=$1
  expected_diagnostic=$2

  case "$probe_output" in
    *"$expected_diagnostic"*) ;;
    *)
      echo "The $description probe failed for an unexpected reason:" >&2
      echo "$probe_output" >&2
      exit 1
      ;;
  esac
}

verify_diagnostic \
  "an imported internal selector" \
  "'internalRevision' is inaccessible due to 'internal' protection level"
verify_diagnostic \
  "an imported fileprivate selector" \
  "'fileRevision' is inaccessible due to 'fileprivate' protection level"
verify_diagnostic \
  "a private-field selector" \
  "has no member 'hidden'"
verify_diagnostic \
  "a computed-property selector" \
  "has no member 'doubledCount'"
verify_diagnostic \
  "a nested-field selector" \
  "has no member 'count'"
verify_diagnostic \
  "a projecting history overload" \
  "extra argument 'hasExactChanges' in call"

verify_diagnostic \
  "an action-bound computed mutation selector" \
  "has no member 'hasDetails'"

echo "Root mutation selectors remain flat, stored-only and respect generated field visibility."
