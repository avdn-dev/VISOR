# VISOR

Macro-powered SwiftUI architecture with source-owned observation, structured view lifetime, deterministic state-history testing, and type-safe navigation.

## Why VISOR?

SwiftUI and Observation answer how a view notices a mutation. Product applications still need to decide where durable state lives, which async work owns that state, when a screen is ready, and how tests prove the complete result of an action.

VISOR gives those decisions one explicit shape:

- Producers publish stable, `Sendable` snapshots through `ObservationChannel`; consumers receive the read-only `ObservationSource` capability.
- `@ViewModel`, `@Bound`, and `@Reaction` generate MainActor State routing and cooperative observation recipes.
- `@StateBinding` routes control writes through synchronous actions; typed effect owners manage replacement, FIFO, or concurrent work with completion handles.
- `@LazyViewModel` owns the generated observation session, gates content on readiness, and applies scene-lifetime policy.
- `VISORTesting` fences one structured action at a time and checks its complete State mutation history.
- `VISORTestDoubles` generates stubs and spies without pulling the production or testing runtime into a service module.
- `Router` centralises typed navigation, modal presentation, top-level destinations, and deep links.

VISOR is aimed at applications with repeated feature modules, service-backed state, async side effects, cheap previews, and tests that should not depend on sleeps or observation races.

## Requirements

- Swift 6.4+ with SwiftSyntax 604
- iOS 17+ / macOS 14+ / tvOS 17+ / watchOS 10+ / visionOS 2+

Consuming targets do not need `MainActorByDefault`. VISOR's library targets are
nonisolated by default, each `@ViewModel` declaration is explicitly
`@MainActor`, and services retain their natural isolation. Generated test
doubles preserve the declaring protocol and consumer target's isolation rather
than imposing a global actor.

## Products

VISOR has four library products:

| Product | Use |
|---|---|
| `VISORObservation` | Isolation-neutral `ObservationChannel` and `ObservationSource` producer contracts |
| `VISOR` | ViewModel, State, SwiftUI, navigation, and architecture macros/runtime |
| `VISORTesting` | Swift Testing integration: `observe`, `perform`, and `expect` |
| `VISORTestDoubles` | `@GenerateStub`, `@GenerateSpy`, and their configuration attributes |

Products do not re-export sibling VISOR products. `VISORTestDoubles` does
re-export Apple's `Observation` module because its peer macros generate
observable types in the importing source file.

## Installation

Add `https://github.com/avdn-dev/VISOR.git` with Swift Package Manager and select
the release you intend to adopt. Use the documentation at that release's tag;
this checkout may include unreleased APIs. To evaluate unreleased changes, add
your VISOR checkout as a local package dependency.

Declare only the products each target imports. A feature that owns a source-backed ViewModel normally needs both observation and architecture:

```swift
.target(
  name: "ProfileFeature",
  dependencies: [
    .product(name: "VISORObservation", package: "visor"),
    .product(name: "VISOR", package: "visor"),
  ]
),
.testTarget(
  name: "ProfileFeatureTests",
  dependencies: [
    "ProfileFeature",
    .product(name: "VISORTesting", package: "visor"),
    .product(name: "VISORTestDoubles", package: "visor"),
  ]
)
```

## Check VISOR source usage

Run the command plugin from a package that declares VISOR as a dependency.

```sh
swift package visor-lint
```

The default checks cover correctness and reliability. Add `--idioms` for
additional suggestions when reviewing or refactoring code.

```sh
swift package visor-lint --idioms
```

The command checks the Swift source and test targets in that package. To select
individual Swift files or directories, pass their paths after the command.
Paths are relative to the consuming package. For Xcode sources or CI, run the
executable from the selected VISOR checkout.

```sh
swift run --package-path /path/to/VISOR visor-lint /path/to/App /path/to/AppTests
```

Both commands accept options before the paths:

- `--idioms`: enable additional idiom suggestions.
- `--strict` / `--warnings-as-errors`: exit with status 1 on warnings as well as errors.
- `--format <text|json>`: emit plain diagnostics (default) or a JSON array of findings.
- `--exclude <pattern>`: skip paths matching a glob or path segment (repeatable).
- `--only <rule[,rule...]>`: run only the named rule IDs (repeatable).
- `--disable <rule[,rule...]>`: skip the named rule IDs (repeatable).
- `--paths-file <file|->`: read newline-separated file or directory paths from a file or stdin.
- `--list-rules`: print every rule ID, severity and mode (supports `--format json`).
- `--version` / `--help`: print version or usage and exit.

The executable prints the file, line, column, severity and rule ID for each finding. It exits with status 0 for a clean run or warnings alone (unless `--strict` is set), 1 for failing findings and 2 for invalid inputs or unreadable files. The plugin reports failures to SwiftPM. Both tools leave source files unchanged.

To silence a reviewed finding on a specific line, place a line comment immediately before it or on the same line:

```swift
// visor-lint:disable:next discarded-action-completion - checks work in progress
await test.perform { sut.handle(.refresh) }

await test.perform { sut.handle(.refresh) } // visor-lint:disable:this discarded-action-completion - checks work in progress
```

Suppression comments require explicit rule IDs. Unknown or missing rule IDs report `invalid-suppression`.

The following **errors** fail the command in both modes.

| Rule ID | The checker reports |
|---|---|
| `recursive-state-binding` | A handler writes its own generated binding in a matching `switch` or `if case` branch |
| `effect-waits-for-itself` | An effect operation directly awaits `finish()` on the same retained owner |
| `routed-factory-without-router` | A visibly routed factory calls the parameterless `makeViewModel()` |
| `unstable-observation-source` | A source getter returns a newly constructed constant or channel source |
| `unretained-effect-owner` | A temporary effect owner submits work, or a new local owner only survives until its function returns the handle or completion |
| `strong-effect-owner` | An owner-aware effect closure explicitly retains the model through `self` |
| `unstable-modal-identity` | A modal destination's ID getter creates a fresh UUID on each read |
| `task-in-action-handler` | A model action handler directly starts an unstructured task |
| `task-in-reaction` | A `@Reaction` method directly starts an unstructured task instead of being `async` or using a retained effect owner |
| `unguarded-lazy-bindings` | A component reads `viewModel.bindings` or constructs bindings for the hosted model, bypassing the observation generation guard |
| `empty-pending-content` | A pending placeholder can have no child to start preparation. Use `ProgressView()` or keep the transparent default. |
| `removed-ready-content` | A lazy component declares the retired presentation method. Move prepared UI into `body`. |
| `early-lazy-access` | A same-file extension connects a flat component's prepared inputs to an initialiser, persistent control or exposed helper |
| `invalid-effect-capacity` | A serial queue receives a zero or negative integer literal for its capacity |
| `serial-effect-self-dependency` | An operation on an unbounded serial queue waits for a new submission to the same queue |
| `invalid-history-capacity` | `observe` receives a zero or negative integer literal for `maximumCommitCountPerAction` |
| `expect-before-perform-completes` | A test checks history on the same handle before its first `perform` or inside an active `perform` |
| `nested-perform` | A test starts a second operation while the same handle is performing one |
| `nested-observation-of-same-model` | A nested observation reuses the same model held in a visible `let` |
| `duplicate-exact-change` | Adjacent equal literals appear in `hasExactChanges` |
| `unawaited-action-handle` | Code writes `await model.handle(...)` without `.wait()`, which does not wait for asynchronous action completion |
| `raw-state-mutation-in-view` | A SwiftUI view writes `state[\.field]` directly or binds `$state[\.field]` / `Bindable(state)[\.field]`, bypassing `@StateBinding` and session guards |
| `unretained-router-in-view` | A SwiftUI view constructs `Router` without `@State`, resetting navigation state on re-evaluation |
| `invalid-deep-link-scheme` | `configureDeepLinks` receives a static URL scheme literal that does not match RFC 3986 |
| `internal-visor-bridge-usage` | Application code references an underscored VISOR macro bridge directly |

The following **warnings** run in both modes. Warnings do not fail the command.

| Rule ID | What to review |
|---|---|
| `misplaced-lazy-presentation` | Move a flat component's toolbar or placeholder into the main declaration so the macro can mount it |
| `manual-model-observation` | Consider a producer-owned source with `@Bound` or `@Reaction` when a model calls `withObservationTracking` directly |
| `prefer-declarative-observation` | Consider `@Bound` or `@Reaction` for a model loop over a declared observation source |
| `prefer-state-binding` | Use a generated binding when a manual setter forwards its input unchanged |
| `unjoined-action-effect` | Check whether an action should return the effect's completion when it immediately returns `.completed` |
| `queued-state-reread` | Capture a submitted value if a later read of `self.state` in the operation could change it |
| `stale-effect-commit` | Check for cancellation before writing state after a suspension in `runWithContext` |
| `unbounded-snapshot-wait` | Give a test or suite a time limit when it uses `waitUntil` on an explicitly typed observation source |
| `polling-in-observation-test` | Replace a `Task.yield()` polling loop in an observation scope with an event or completion |
| `sleep-in-observation-test` | Replace `Task.sleep` in an observation scope with an event, completion, or injected clock |
| `invalid-suppression` | Fix an unknown or missing rule ID in a `visor-lint:disable` comment |

The **additional warnings** below only run with `--idioms`. Check that each
suggestion preserves the intended behaviour before changing the code.

| Rule ID | What to review |
|---|---|
| `prefer-action-sender` | Pass the stable sender to a child when a closure only forwards its action |
| `prefer-synthesised-initialisation` | Let the model macro assign dependencies and construct default state |
| `prefer-effect-owner` | Consider `LatestEffect` for cancellation immediately followed by task replacement |
| `redundant-action-completion` | Simplify `ActionCompletion.all` when its array literal has zero or one element |
| `prefer-direct-perform` | Pass a simple action to `perform` when the operation only dispatches and joins that action |
| `discarded-action-completion` | Check whether a test intentionally discards the observed model's action completion inside `perform`, for example to check work in progress |
| `redundant-task-around-action-dispatch` | Call synchronous `handle(_:)` or `send(_:)` directly instead of wrapping fire-and-forget `Task { await ...handle(...).wait() }` |
| `non-view-router-content-closure` | Extract a dedicated `View` type and pass its initialiser (such as `PushContent.init`) to `RouterHost` or `RouterStack` |
| `direct-router-in-lazy-view` | Route navigation through ViewModel actions instead of reading `@Environment(Router.self)` or calling `NavigationButton` in a `@LazyViewModel` view |
| `missing-discardable-result-on-handle` | Add `@discardableResult` to a `@ViewModel` `handle(_:) -> ActionCompletion` method |

The observation checks follow direct statements in named `observe` closures.
They stop inferring ordering when the handle is passed to an unknown helper.
The exact history check compares adjacent Boolean, integer, nil and plain
string literals. It leaves computed members and interpolations to the runtime.

Checks use SwiftSyntax on each authored file. They recognise direct imports,
declarations, calls, and simple local constants. Type aliases, re-exported
imports, declarations in other files, and calls through helpers can require
compiler information or review. Keep running the compiler and tests alongside
the checker. The executable and plugin are build-time tools.

## Quick start

```swift
import Observation
import SwiftUI
import VISOR
import VISORObservation

struct ProfileSnapshot: Equatable, Sendable {
  var name: String
  var email: String
}

// The producer mutates ordinary State. Consumers receive read-only snapshots.
@MainActor
final class ProfileService {
  @ObservationState
  private(set) var profile: ProfileSnapshot

  init(snapshot: ProfileSnapshot) {
    profile = snapshot
  }

  func refresh() async {
    withMutableProfile { profile in
      profile.name = "Alice"
      profile.email = "alice@example.com"
    }
  }
}

@MainActor
@Observable
@ViewModel
final class ProfileViewModel {
  final class State {
    @Bound(
      source: \ProfileViewModel.profileService.profileSnapshots,
      selecting: \ProfileSnapshot.name)
    private(set) var name = ""

    @Bound(
      source: \ProfileViewModel.profileService.profileSnapshots,
      selecting: \ProfileSnapshot.email)
    private(set) var email = ""
  }

  enum Action { case refresh }

  let profileService: ProfileService

  @discardableResult
  func handle(_ action: Action) -> ActionCompletion {
    switch action {
    case .refresh:
      return refresh.run { [profileService] in
        await profileService.refresh()
      }.completion
    }
  }

  private let refresh = LatestEffect()
}

@LazyViewModel(ProfileViewModel.self)
struct ProfileScreen: View {
  var body: some View {
    ProfileContent(state: state) { [send] in
      send(.refresh)
    }
  }
}

struct ProfileContent: View {
  let state: ProfileViewModel.State
  let onRefresh: () -> Void

  var body: some View {
    VStack {
      Text(state.name)
      Text(state.email)
      Button("Refresh", action: onRefresh)
    }
  }
}

let service = ProfileService(
  snapshot: ProfileSnapshot(name: "Loading", email: ""))

ProfileScreen()
  .environment(ProfileViewModel.Factory {
    ProfileViewModel(profileService: service)
  })
```

`@ViewModel` synthesises `let state: State` and `init(profileService:)` here.
The nested `State` type remains authored; the macro supplies its Observation
accessors and routed selectors. For construction rules, see
[State initialisation](Sources/VISOR/VISOR.docc/Architecture.md#state-initialisation).

`ProfileScreen` receives prepared state after the initial projections and
immediate reactions reconcile. Both projections read one producer snapshot.
The factory creates one model per mounted component identity.

| Prepared input | Typical use |
|---|---|
| `state` | Read the current non-optional model state |
| `bindings` | Edit fields with generated `@StateBinding` actions |
| `send` | Dispatch an action while the current owner can accept it |
| `viewModel` | Call an ordinary method, including async work owned by a SwiftUI task |

Use ordinary closures for child controls. Keep helpers that read prepared
inputs private. To customise `pendingContent` or `failureContent`, prefer a
stored property holding a concrete `View` type (`private static let` for fixed
content, or a stored `private let` initialised in `init` when it depends on
inputs), or use a computed property when it needs `@State` or `@Environment`.
Keep the placeholders and toolbar in the component struct so the macro can see
them.
Use `private func toolbar(_ status: Status) -> some ToolbarContent`
when a toolbar must remain available during preparation. Its state is optional.
Keep independent screens, navigation and long-lived editor tasks in a parent
view. See [View and Content](Sources/VISOR/VISOR.docc/Architecture.md#view-and-content).

Run `swift package visor-lint --idioms` to check same-file extensions and
review optional suggestions. The compiler also checks early reads within the
component declaration.

Observation follows the screen's SwiftUI structural identity, not each appearance.
Removing the screen cancels observation and joins teardown before its ViewModel
identity can be claimed again. Explicit scene-pause policies still withdraw
content and reconcile fresh snapshots before restoring it.

## Observation declarations

VISOR accepts exactly four source-backed declaration forms:

```swift
@Bound(source: \FeatureViewModel.service.valueSnapshots)
private(set) var value = Value.empty

@Bound(
  source: \FeatureViewModel.service.featureSnapshots,
  selecting: \FeatureSnapshot.value)
private(set) var value = Value.empty

@Reaction(source: \FeatureViewModel.service.valueSnapshots)
func valueChanged(_ value: Value) { ... }

@Reaction(
  source: \FeatureViewModel.service.featureSnapshots,
  selecting: \FeatureSnapshot.value)
func valueChanged(_ value: Value) async { ... }
```

Source-backed `@Polled`, debounce, and throttle declarations are deliberately absent. Durable latest state belongs in a producer-owned source. Elapsed-time work belongs in an explicitly structured task with an injected `Clock`. Lossless events need an event-specific buffered contract rather than a latest-state source.

## Model-owned bindings and effects

Annotate a single-payload action to keep direct binding syntax while moving
validation and side effects into the ViewModel:

```swift
enum Action {
  @StateBinding(\State.isFocusEnabled)
  case focusChanged(Bool)
}

@discardableResult
func handle(_ action: Action) -> ActionCompletion {
  switch action {
  case .focusChanged(let enabled):
    updateState(\.isFocusEnabled, to: enabled)
  }
  return .completed
}

// Inside the prepared body
Toggle("Focus Mode", isOn: bindings.isFocusEnabled)
```

Only properties selected by `@StateBinding` actions expose generated bindings;
unannotated fields have no binding selector. Binding writes call the handler
synchronously. `updateState` and source
projections commit without dispatching an action again. Every action handler
returns `ActionCompletion`: `.completed` for synchronous work, or an effect
handle's `.completion` for asynchronous work. Call `await model.handle(.action).wait()`
when completion matters; binding setters discard the value. Each model lazily
retains one stable binding root, including models with authored initialisers.
Raw State writes never dispatch actions.

The same annotation also supports get-only computed State properties:

```swift
// Inside State:
var isPickerPresented: Bool { activeSheet == .picker }

// Inside Action:
@StateBinding(\State.isPickerPresented)
case pickerPresentationChanged(Bool)

// Inside the prepared body
Toggle("Picker", isOn: bindings.isPickerPresented)
```

The handler updates the underlying stored state. No inverse setter or duplicate
Boolean is needed. Computed selectors cannot be passed to `updateState` or
strict mutation-history expectations. See [Action bindings and managed effects](Sources/VISOR/VISOR.docc/BindingsAndEffects.md).

Retain a `LatestEffect` for replaceable preparation, `SerialEffectQueue` for
ordered events, or `ConcurrentEffects` for independent work. Each submission
returns a handle with `value()`, `result`, and `cancel()`. The receiver API
captures its target weakly and suppresses cancelled or superseded results:

```swift
search.run(for: self) { [service] in
  try await service.search(query)
} receive: { model, result in
  model.applySearchResult(result)
}
```

See [Action bindings and managed effects](Sources/VISOR/VISOR.docc/BindingsAndEffects.md)
for toggling, queue admission, authored initialisers, lifetime, and complete
effect testing.

## One-shot coordination

`OneShotLatch<Value>` shares one winning `Sendable` value with every current and
future waiter. `resolve(_:)` is synchronous, thread-safe, and returns whether
that call won; `wait()` suspends without blocking, and `resolvedValue` provides
a synchronous snapshot. The latch owns no tasks, deadlines, or cancellation
policy. Its owner must resolve it on every terminal path, using `Result` or a
domain-specific outcome when failures or cancellation are possible.

## Testing

Import `VISORTesting` in Swift Testing targets:

```swift
import Testing
import VISORTesting

@Test
@MainActor
func refreshPublishesACompleteStateHistory() async throws {
  let service = ProfileService(
    snapshot: ProfileSnapshot(name: "Before", email: "before@example.com"))
  let sut = ProfileViewModel(profileService: service)

  try await observe(sut) { test in
    await test.perform(.refresh)

    test.expect(\.name, hasExactChanges: ["Alice"])
    test.expect(\.email, alwaysSatisfies: { !$0.isEmpty })
  }
}
```

`observe` starts and reconciles the generated session before entering the body. Each `perform` captures an action baseline, joins the handler's returned completion (or awaits the supplied operation), and fences every participating source before closing the replayable window. `hasExactChanges` matches the complete distinct post-baseline trace; `alwaysSatisfies` checks the baseline and every completed commit.

Generated doubles live in their own product:

```swift
import VISORTestDoubles

@GenerateStub(.sendable)
@GenerateSpy(.sendable)
nonisolated protocol AnalyticsService: Sendable {
  func record(_ event: AnalyticsEvent)
}
```

### Actor-isolated test doubles

For a protocol explicitly isolated to `@MainActor`, `.sendable` generated doubles
retain MainActor ownership instead of introducing nonisolated async witnesses.
Measurement closures and results can remain non-Sendable when they stay on that
actor. Nonisolated Sendable protocols continue to use lock-protected storage.

An explicitly MainActor-isolated protocol may also inherit `Sendable` with
ordinary `@GenerateSpy` and `@GenerateStub`; the actor already protects their
mutable storage, so `.sendable` is optional for these protocols.

## Documentation

The hosted [DocC documentation](https://avdn-dev.github.io/VISOR/documentation/) covers architecture, observation, action bindings and effects, testing, linting, navigation, and deep linking.

For upgrades, consult the [observation migration guide](MIGRATION_V11.md),
[binding migration guide](MIGRATION_V12.md),
[action completion migration guide](MIGRATION_V13.md) and
[component migration guide](MIGRATION_V14.md).

## Licence

MIT — see [LICENSE](LICENSE).
