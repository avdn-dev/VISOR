#!/bin/sh

set -eu

repository_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$repository_root"

run_stage() {
  stage_description=$1
  shift

  printf '\n==> %s\n' "$stage_description"
  "$@"
}

usage() {
  printf '%s\n' \
    "usage: scripts/validate.sh [style | root <debug|release|all> | external <debug|release|all> <package-path> | api | documentation [output-path]]" \
    >&2
}

swift_syntax_already_pinned() {
  resolved_file=$1
  expected_version=$2

  [ -f "$resolved_file" ] || return 1
  awk -v expected="$expected_version" '
    /"identity"[[:space:]]*:[[:space:]]*"swift-syntax"/ { in_pin = 1; next }
    in_pin && /"version"[[:space:]]*:/ {
      line = $0
      sub(/^.*"version"[[:space:]]*:[[:space:]]*"/, "", line)
      sub(/".*$/, "", line)
      found = (line == expected)
      exit(found ? 0 : 1)
    }
    in_pin && /^[[:space:]]*\}/ { in_pin = 0 }
    END { exit(found ? 0 : 1) }
  ' "$resolved_file"
}

# CI sets VISOR_SWIFT_SYNTAX_VERSION to a release that has a prebuilt for its
# toolchain, so SwiftPM can skip compiling swift-syntax from source.
pin_swift_syntax() {
  pin_description=$1
  shift

  if [ -n "${VISOR_SWIFT_SYNTAX_VERSION:-}" ]; then
    package_root=$repository_root
    prev_arg=
    for arg in "$@"; do
      if [ "$prev_arg" = "--package-path" ]; then
        package_root=$arg
        break
      fi
      case "$arg" in
        --package-path=*)
          package_root=${arg#--package-path=}
          break
          ;;
      esac
      prev_arg=$arg
    done

    if swift_syntax_already_pinned "$package_root/Package.resolved" "$VISOR_SWIFT_SYNTAX_VERSION"; then
      return 0
    fi

    printf '\n==> %s\n' "$pin_description swift-syntax $VISOR_SWIFT_SYNTAX_VERSION pin"
    swift package "$@" resolve
    swift package "$@" resolve --version "$VISOR_SWIFT_SYNTAX_VERSION" swift-syntax
  fi
}

release_scratch_path_for() {
  package_dir=$(CDPATH= cd -- "$1" && pwd)
  printf '%s\n' "$package_dir/.build/release-scratch"
}

run_tests() {
  test_description=$1
  test_configuration=$2
  manifest_caching=$3
  package_dir=$4
  shift 4

  case "$test_configuration" in
    debug)
      if [ "$manifest_caching" = "disable" ]; then
        run_stage "$test_description debug tests" swift test --disable-build-manifest-caching "$@"
      else
        run_stage "$test_description debug tests" swift test "$@"
      fi
      ;;
    release)
      release_scratch=$(release_scratch_path_for "$package_dir")
      if [ "$manifest_caching" = "disable" ]; then
        run_stage "$test_description release tests" swift test --scratch-path "$release_scratch" --disable-build-manifest-caching -c release "$@"
      else
        run_stage "$test_description release tests" swift test --scratch-path "$release_scratch" -c release "$@"
      fi
      ;;
    all)
      run_tests "$test_description" debug "$manifest_caching" "$package_dir" "$@"
      run_tests "$test_description" release "$manifest_caching" "$package_dir" "$@"
      ;;
    *)
      printf 'unsupported test configuration: %s\n' "$test_configuration" >&2
      usage
      return 2
      ;;
  esac
}

run_style_check() {
  pin_swift_syntax "Root"
  run_stage "Airbnb Swift style" \
    swift package --allow-writing-to-package-directory format \
      --lint \
      --paths \
      Package.swift \
      Plugins \
      Tests/VISORLintTests \
      Sources \
      Tests/VISORMacroTests \
      Tests/VISORObservationTests \
      Tests/VISORTestDoublesTests \
      Tests/VISORTestingTests \
      Tests/VISORTests \
      Tests/Fixtures/V11RootGatewayExternalProof/Package.swift \
      Tests/Fixtures/V11RootGatewayExternalProof/Sources \
      Tests/Fixtures/V11RootGatewayExternalProof/Tests \
      Tests/Fixtures/V11RootTestingExternalProof/Package.swift \
      Tests/Fixtures/V11RootTestingExternalProof/Sources \
      Tests/Fixtures/V11RootTestingExternalProof/Tests \
      Tests/Fixtures/V11RootTestDoublesExternalProof/Package.swift \
      Tests/Fixtures/V11RootTestDoublesExternalProof/Sources \
      Tests/Fixtures/V11RootTestDoublesExternalProof/Tests
}

run_root_tests() {
  test_configuration=$1

  if [ "$test_configuration" = "release" ]; then
    pin_swift_syntax "Root" --scratch-path "$(release_scratch_path_for "$repository_root")"
  else
    pin_swift_syntax "Root"
  fi
  run_tests "Root" "$test_configuration" cached "$repository_root"
}

run_api_contracts() {
  pin_swift_syntax "Root"
  pin_swift_syntax "Gateway" --package-path Tests/Fixtures/V11RootGatewayExternalProof
  run_stage "Root VISOR lint command" swift package visor-lint --idioms
  run_stage "Downstream VISOR lint command" \
    sh Tests/Fixtures/V11RootGatewayExternalProof/verify-lint-plugin.sh
  run_stage "Gateway access-control contracts" \
    sh Tests/Fixtures/V11RootGatewayExternalProof/verify-access-control.sh
  pin_swift_syntax "Testing" --package-path Tests/Fixtures/V11RootTestingExternalProof
  run_stage "Testing selector contracts" \
    sh Tests/Fixtures/V11RootTestingExternalProof/verify-selector-contracts.sh
}

documentation_workspace=

clean_documentation_workspace() {
  case "$documentation_workspace" in
    /tmp/visor-docc-validation.*)
      rm -rf -- "$documentation_workspace"
      ;;
    "") ;;
    *)
      printf 'refusing to remove unexpected documentation workspace: %s\n' \
        "$documentation_workspace" >&2
      return 1
      ;;
  esac
}

trap clean_documentation_workspace EXIT

install_documentation_entry_points() {
  documentation_site=$1

  for landing_page_file in \
    "$documentation_site/data/documentation.json" \
    "$documentation_site/documentation/index.html"
  do
    if [ ! -f "$landing_page_file" ]; then
      printf 'missing combined documentation landing page: %s\n' \
        "$landing_page_file" >&2
      return 1
    fi
  done

  # DocC's renderer has no route for the site root, so the copy of its shell
  # there reports a missing page. Send the root to the combined landing page,
  # and keep the shell for unknown paths so they render DocC's not-found page.
  cp "$documentation_site/documentation/index.html" "$documentation_site/404.html"
  cat >"$documentation_site/index.html" <<'EOF'
<!doctype html>
<html lang="en-AU">
<head>
  <meta charset="utf-8">
  <meta http-equiv="refresh" content="0; url=documentation/">
  <title>VISOR Documentation</title>
</head>
<body>
  <p><a href="documentation/">VISOR Documentation</a></p>
</body>
</html>
EOF
}

run_documentation() {
  docc_scratch_path=${VISOR_DOCC_SCRATCH_PATH:-"$repository_root/.build/docc"}

  if [ "$#" -eq 0 ]; then
    documentation_workspace=$(mktemp -d /tmp/visor-docc-validation.XXXXXX)
    documentation_output="$documentation_workspace/archive"
  else
    case "$1" in
      docs|"$repository_root/docs")
        documentation_output="$repository_root/docs"
        ;;
      *)
        printf 'unsupported documentation output path: %s\n' "$1" >&2
        return 2
        ;;
    esac
  fi

  mkdir -p "$documentation_output" "$docc_scratch_path"
  documentation_output=$(CDPATH= cd -- "$documentation_output" && pwd)

  case "$documentation_output" in
    "$repository_root/docs"|/tmp/visor-docc-validation.*/*|/private/tmp/visor-docc-validation.*/*) ;;
    *)
      printf 'unsupported documentation output path: %s\n' \
        "$documentation_output" >&2
      return 2
      ;;
  esac

  pin_swift_syntax "Root DocC" --scratch-path "$docc_scratch_path"

  printf '\n==> %s\n' "Combined public-product DocC archive"
  swift package \
    --scratch-path "$docc_scratch_path" \
    --allow-writing-to-directory "$documentation_output" \
    generate-documentation \
    --target VISORObservation \
    --target VISOR \
    --target VISORTesting \
    --target VISORTestDoubles \
    --enable-experimental-combined-documentation \
    --output-path "$documentation_output" \
    --experimental-skip-synthesized-symbols \
    --warnings-as-errors \
    --transform-for-static-hosting \
    --hosting-base-path VISOR

  run_stage "Documentation site entry points" \
    install_documentation_entry_points "$documentation_output"
}

run_complete_validation() {
  run_style_check
  run_root_tests all

  for proof_package in \
    Tests/Fixtures/V11RootGatewayExternalProof \
    Tests/Fixtures/V11RootTestingExternalProof \
    Tests/Fixtures/V11RootTestDoublesExternalProof
  do
    pin_swift_syntax "$proof_package" --package-path "$proof_package"
    run_tests "$proof_package" all disable "$proof_package" --package-path "$proof_package"
  done

  run_api_contracts
  run_documentation

  run_stage "Unstaged whitespace checks" git diff --check
  run_stage "Staged whitespace checks" git diff --cached --check

  printf '\nVISOR validation passed.\n'
}

if [ "$#" -eq 0 ]; then
  run_complete_validation
  exit 0
fi

mode=$1
shift

case "$mode" in
  style)
    if [ "$#" -ne 0 ]; then
      usage
      exit 2
    fi
    run_style_check
    ;;
  root)
    if [ "$#" -ne 1 ]; then
      usage
      exit 2
    fi
    run_root_tests "$1"
    ;;
  external)
    if [ "$#" -ne 2 ]; then
      usage
      exit 2
    fi
    configuration=$1
    proof_package=$2
    if [ "$configuration" = "release" ]; then
      pin_swift_syntax "$proof_package" \
        --package-path "$proof_package" \
        --scratch-path "$(release_scratch_path_for "$proof_package")"
    else
      pin_swift_syntax "$proof_package" --package-path "$proof_package"
    fi
    run_tests "$proof_package" "$configuration" disable "$proof_package" --package-path "$proof_package"
    ;;
  api)
    if [ "$#" -ne 0 ]; then
      usage
      exit 2
    fi
    run_api_contracts
    ;;
  documentation)
    if [ "$#" -gt 1 ]; then
      usage
      exit 2
    fi
    run_documentation "$@"
    ;;
  *)
    usage
    exit 2
    ;;
esac
