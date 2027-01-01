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
  --target RootGatewayAccessControlProbe

# One whole-module compiler process type-checks each probe batch against the
# products built above, so every diagnostic of a batch is reported together. A
# build may stop at its first failed compile job and hide the diagnostics
# expected from the others. Type-checking ends before SIL diagnostics, so a
# probe must be rejected by then.
bin_path=$(swift build --package-path "$proof_directory" --scratch-path "$scratch_path" -c "$configuration" --show-bin-path)
probe_module_cache="$bin_path/visor-probe-module-cache"
mkdir -p "$probe_module_cache"

# SwiftPM's native build system keeps modules in a Modules directory and
# suffixes macro executables with -tool.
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

typecheck_probe() {
  target=$1
  shift

  if [ "$configuration" = "debug" ]; then
    set -- -D DEBUG "$@"
  fi

  xcrun swiftc \
    -typecheck \
    -whole-module-optimization \
    -module-name "$target" \
    -swift-version 6 \
    -parse-as-library \
    -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path "$probe_module_cache" \
    -D SWIFT_PACKAGE \
    -I "$modules_path" \
    -load-plugin-executable "$macro_plugin#VISORMacros" \
    -load-plugin-executable "$observation_macro_plugin#VISORObservationMacros" \
    "$@" \
    "$proof_directory/Sources/$target"/*.swift
}

probe_output=

verify_probe_compiles() {
  target=$1

  if ! probe_output=$(typecheck_probe "$target" 2>&1); then
    echo "The $target probes must compile while no probe is enabled:" >&2
    echo "$probe_output" >&2
    exit 1
  fi
}

run_rejected_batch() {
  target=$1
  description=$2
  shift 2

  set +e
  probe_output=$(typecheck_probe "$target" "$@" 2>&1)
  status=$?
  set -e

  if [ "$status" -eq 0 ]; then
    echo "Expected $description to fail, but the target compiled." >&2
    exit 1
  fi
}

report_missing_diagnostic() {
  description=$1

  echo "The $description probe failed for an unexpected reason:" >&2
  echo "$probe_output" >&2
  exit 1
}

verify_inaccessible() {
  member=$1
  access_level=${2:-package}

  case "$probe_output" in
    *"'$member' is inaccessible due to '$access_level' protection level"*|\
    *"'$member' initializer is inaccessible due to '$access_level' protection level"*) ;;
    *) report_missing_diagnostic "$member access" ;;
  esac
}

verify_get_only() {
  member=$1

  case "$probe_output" in
    *"'$member' is a get-only property"*) ;;
    *) report_missing_diagnostic "$member assignment" ;;
  esac
}

verify_hidden_type() {
  type_name=$1

  case "$probe_output" in
    *"module 'VISOR' has no member named '$type_name'"*|*"cannot find '$type_name' in scope"*) ;;
    *) report_missing_diagnostic "$type_name access" ;;
  esac
}

verify_probe_compiles RootGatewayAccessControlProbe
verify_probe_compiles RootObservationAccessControlProbe

run_rejected_batch \
  RootGatewayAccessControlProbe \
  "lazy view declarations" \
  -DVISOR_PROBE_LAZY_DECLARATIONS

for diagnostic in \
  'Declare persistent controls as private func toolbar(_ status: Status)' \
  'Declare pendingContent as a view property' \
  'Declare failureContent as a view property' \
  '@LazyViewModel reserves `state`'
do
  case "$probe_output" in
    *"error: $diagnostic"*) ;;
    *) report_missing_diagnostic "$diagnostic" ;;
  esac
done

# Count compiler headers only. The source excerpts repeat the messages.
if [ "$(printf '%s\n' "$probe_output" | grep -c ': error:')" -ne 4 ]; then
  echo "Expected one error per invalid lazy view declaration, without follow-on errors." >&2
  echo "$probe_output" >&2
  exit 1
fi

run_rejected_batch \
  RootGatewayAccessControlProbe \
  "gateway access-control probes" \
  -DVISOR_PROBE_LAZY_VIEW_MODEL \
  -DVISOR_PROBE_FIELD_NAME \
  -DVISOR_PROBE_FIELD_IDENTITY \
  -DVISOR_PROBE_FIELD_ELIGIBILITY \
  -DVISOR_PROBE_ERASED_READ \
  -DVISOR_PROBE_SHEET_SETTER \
  -DVISOR_PROBE_FULL_SCREEN_SETTER \
  -DVISOR_PROBE_ROUTER_LEVEL \
  -DVISOR_PROBE_ROUTER_ROOT_DESTINATION \
  -DVISOR_PROBE_ROUTER_IS_ACTIVE \
  -DVISOR_PROBE_ROUTER_SELECTION_SOURCE_SETTER \
  -DVISOR_PROBE_ROUTER_SELECTION_CHANNEL

verify_inaccessible state private
verify_inaccessible bindings private
verify_inaccessible send private
verify_inaccessible viewModel private
verify_inaccessible name
verify_inaccessible identity
verify_inaccessible isDirectReference
verify_inaccessible read
verify_get_only presentingSheet
verify_get_only presentingFullScreen
verify_inaccessible level
verify_inaccessible rootDestination
verify_inaccessible isActive
verify_get_only selectedRootValues
verify_inaccessible selectedRootChannel private

run_rejected_batch \
  RootGatewayAccessControlProbe \
  "erased gateway metadata probes" \
  -DVISOR_PROBE_ERASED_NAME \
  -DVISOR_PROBE_ERASED_IDENTITY

verify_inaccessible name
verify_inaccessible identity

run_rejected_batch \
  RootObservationAccessControlProbe \
  "observation lifecycle access-control probes" \
  -DVISOR_PROBE_VISITOR_INIT \
  -DVISOR_PROBE_SESSION \
  -DVISOR_PROBE_LANE \
  -DVISOR_PROBE_RECIPE \
  -DVISOR_PROBE_SOURCE_IDENTITY \
  -DVISOR_PROBE_RECIPE_FACTORY

verify_inaccessible _ObservationRecipeVisitor
verify_hidden_type _ObservationSession
verify_hidden_type _ObservationLane
verify_hidden_type _ObservationRecipe
verify_inaccessible _visorIdentity
verify_inaccessible _visorMakeObservationRecipes

# The finality diagnostic does not name its class, so each rejected class has
# its own run.
verify_requires_final() {
  description=$1

  case "$probe_output" in
    *"@ViewModel requires a final class; share behaviour through composition instead of inheritance"*) ;;
    *) report_missing_diagnostic "$description" ;;
  esac
}

run_rejected_batch \
  RootGatewayAccessControlProbe \
  "the non-final ViewModel contract" \
  -DVISOR_PROBE_NON_FINAL_MODEL

verify_requires_final "non-final ViewModel"

run_rejected_batch \
  RootGatewayAccessControlProbe \
  "the open ViewModel contract" \
  -DVISOR_PROBE_OPEN_MODEL

verify_requires_final "open ViewModel"

run_rejected_batch \
  RootGatewayAccessControlProbe \
  "ViewModel subclass, binding payload and conditional declaration contracts" \
  -DVISOR_PROBE_BINDING_PAYLOAD \
  -DVISOR_PROBE_CONDITIONAL_BINDING_ACTION \
  -DVISOR_PROBE_MODEL_SUBCLASS

case "$probe_output" in
  *"inheritance from a final class 'NonisolatedBindingViewModel'"*) ;;
  *) report_missing_diagnostic "ViewModel subclass" ;;
esac

case "$probe_output" in
  *"cannot convert value of type 'Int' to expected argument type 'String'"*) ;;
  *) report_missing_diagnostic "binding payload type" ;;
esac

case "$probe_output" in
  *"@StateBinding cases must be declared directly in Action, outside conditional compilation blocks"*) ;;
  *) report_missing_diagnostic "conditional Action binding" ;;
esac

echo "Root gateway metadata and observation lifecycle controls remain package-inaccessible."

run_rejected_batch \
  RootGatewayAccessControlProbe \
  "action-only and computed binding contracts" \
  -DVISOR_PROBE_PROJECTION_UPDATE \
  -DVISOR_PROBE_PROJECTION_SETTER \
  -DVISOR_PROBE_PROJECTION_PAYLOAD \
  -DVISOR_PROBE_V12_BINDING_NAMESPACE

verify_get_only isDisabled
case "$probe_output" in
  *"cannot convert value of type 'Bool' to expected argument type 'String'"*) ;;
  *) report_missing_diagnostic "computed binding payload type" ;;
esac
case "$probe_output" in
  *"has no member 'isDisabled'"*) ;;
  *) report_missing_diagnostic "computed binding updateState" ;;
esac

for missing_member in bindableState displayOnly hidden preparedValue projectedRevision reactedRevision
do
  case "$probe_output" in
    *"has no member '$missing_member'"*|*"has no dynamic member '$missing_member'"*) ;;
    *) report_missing_diagnostic "model binding namespace: $missing_member" ;;
  esac
done

echo "Only annotated properties expose bindings; computed properties retain their stored-field mutation boundaries."

run_rejected_batch \
  RootGatewayAccessControlProbe \
  "synchronous action completion contracts" \
  -DVISOR_PROBE_ACTION_HANDLER

for rejected_model in LegacyAsyncHandler LegacyVoidHandler AsyncCompletionHandler
do
  case "$probe_output" in
    *"type '$rejected_model' does not conform to protocol 'ViewModel'"*) ;;
    *) report_missing_diagnostic "$rejected_model action handler" ;;
  esac
done

echo "ViewModel actions require synchronous dispatch returning ActionCompletion."
