# Testing

Fence structured actions, inspect complete State histories, and generate isolated service doubles.

## Products and imports

VISOR separates testing by responsibility:

- `VISORTesting` integrates the source-backed ViewModel runtime with Swift Testing.
- `VISORTestDoubles` provides stub and spy macros without depending on `VISOR`, `VISORObservation`, SwiftUI, or Swift Testing. It re-exports Apple Observation because generated peers are observable.

A ViewModel test can import both when it needs both capabilities:

```swift
import Testing
import VISORTesting
import VISORTestDoubles
```

Import every module whose symbols the file spells; neither testing product
re-exports a sibling VISOR product. A file that only declares generated doubles
needs only `VISORTestDoubles`—it supplies the Observation import required by
the generated peer.

## Observation tests

`observe` owns one source-backed observation session for the duration of its body:

```swift
@Test
@MainActor
func refreshChangesPhaseAndCount() async throws {
  let service = SyncService(snapshot: .initial)
  let sut = SyncViewModel(service: service)

  try await observe(sut) { test in
    await test.perform(.refresh)

    test.expect(
      \.phase,
      hasExactChanges: [.loading, .loaded])
    test.expect(
      \.count,
      hasExactChanges: [1])
    test.expect(
      \.error,
      alwaysSatisfies: { $0 == nil })
  }
}
```

Before entering the body, `observe` opens every generated source, reconciles its finite startup frontier, applies all initial bindings, awaits all immediate initial reactions, and verifies whole-session readiness. This removes the usual race between starting observation and performing the first action.

Only one `observe` scope may reserve a State identity at a time. The `ObservationTest` handle is valid only inside its body; escaping and later using it records a Swift Testing issue. Teardown normally cancels and joins the session before `observe` returns.

## perform

Each `perform` creates one action window:

1. atomically capture every supported State baseline and activate the journal;
2. dispatch the action and join its returned completion, or await the supplied operation;
3. pause every participating source at a finite frontier;
4. drain and acknowledge the resulting generated bindings and reactions; and
5. close a replayable history window.

Dispatch the ViewModel's `Action` directly:

```swift
await test.perform(.refresh)
```

Or fence an arbitrary MainActor operation:

```swift
await test.perform {
  sut.state[\.query] = "Swift"
}
```

Throwing and result-bearing operations preserve their ordinary control flow:

```swift
let value = try await test.perform {
  try await sut.loadValue()
}
```

For `perform(.action)`, the handler's returned `ActionCompletion` defines the
work to join. It includes the selected effects' operation unwinding and
synchronous delivery, but not unrelated submissions. The source fence then
includes their participating source projections and reactions. A joined failure
or cancellation is not success; assert the model's domain outcome as needed.

For closure-based `perform`, the supplied operation's return is the action
boundary. Explicitly call `await sut.handle(.action).wait()` inside such a
closure when the action's completion matters. Fire-and-forget work does not
extend the window; later mutations are outside matching input and are retained
only as bounded diagnostic context. Await completion rather than sleeping or
polling State.

One closed window supports several non-consuming expectations. A later `perform` starts a new baseline and history.

## expect

Expectations use generated flat selectors with the spelling `\.field`. They inspect the most recently closed `perform` window and report mismatches through `Issue.record` at the expectation call site.

### Exact distinct history

`hasExactChanges` requires the complete distinct post-baseline trace to equal the expected array:

```swift
test.expect(
  \.phase,
  hasExactChanges: [.loading, .loaded])

test.expect(
  \.error,
  hasExactChanges: []) // no distinct change
```

Adjacent equal commits are collapsed for an `Equatable` field. An expected array containing adjacent duplicate values is invalid because it cannot describe the distinct trace. This is exact matching, not subsequence or eventual-value matching.

### Baseline-inclusive invariant

`alwaysSatisfies` requires the action baseline and every completed commit to satisfy a predicate:

```swift
test.expect(
  \.progress,
  alwaysSatisfies: { (0...1).contains($0) })
```

Use it for positive invariants and non-`Equatable` value fields. It is not a substitute for exact non-`Equatable` history.

### History boundary

Strict history applies to supported top-level stored State fields. It does not project nested members or computed properties. Direct reference-valued fields and values dynamically containing an outer reference are rejected rather than compared by mutable alias. Stable value semantics inside optionals and containers remain the caller's responsibility.

Production Observation still supports a reference field; this restriction applies only to strict historical matching of the reference itself.

## Infrastructure failures

VISOR records one Swift Testing issue for an expectation mismatch or an observation-infrastructure failure. A running scope is poisoned after infrastructure failure so later operations cannot appear trustworthy. Examples include source termination, State identity replacement, overlapping scopes, journal exhaustion, and use of an ended handle.

Cancellation remains cancellation, and an error thrown by the test body or performed domain operation remains that error. A result already produced by a result-bearing operation is not replaced with a fabricated infrastructure result.

## Concurrency helpers

`VISORTesting` provides deterministic synchronisation primitives so tests do not rely on sleeps or `Task.yield()` loops:

- `ControllableOperation`: prepare an invocation synchronously before starting it, wait for it to start, cancel, or finish (`waitUntilStarted`, `waitUntilCancelled`, `waitUntilFinished`), and resolve individual invocations (`resolve(_:with:)`) or all invocations (`resolveAllInvocations(with:)`) on demand.
- `TestBarrier`: a one-shot rendezvous (`arriveAndWait()`, `waitUntilArrived(count:)`) that coordinates concurrent tasks until the expected participant count arrives.
- `TestEventCounter`: a thread-safe counter (`record()`, `wait()`, `wait(untilEventCount:)`) for deterministic event acknowledgement across tasks.
- `ObservationSource.waitUntil(_:)`: awaits a snapshot matching a predicate on an observation source. Always pair it with a Swift Testing `.timeLimit(...)` trait on the test or suite.
- `observe(_:maximumCommitCountPerAction:sourceLocation:_:)`: raises or narrows the default 8,000 raw-commit bound per `perform` window when an action intentionally writes a high volume of State updates.

## Generated test doubles

Import `VISORTestDoubles` where the protocol and generated peers are declared.
No separate Observation import is required.

### @GenerateStub

Apply `@GenerateStub` to a protocol to create `Stub<Name>` with configurable properties, return values, and throwing results (for custom implementation closures, use `@GenerateSpy`):

```swift
import VISORTestDoubles

@GenerateStub
protocol ProfileService {
  var name: String { get }
  func load() async throws -> [Profile]
}

let stub = StubProfileService()
stub.name = "Preview"
stub.loadResult = .success([.preview])
```

Throwing methods generate a `<method>Result: Result<ReturnType, Failure>` property so tests can configure either `.success(...)` or `.failure(...)`. Non-throwing methods generate `<method>ReturnValue`.

Generated defaults cover common scalar, optional, collection, `Data`, `Decimal`, and finished `AsyncStream` types. A custom property type without a known default uses an implicitly unwrapped optional; a custom method result fails fast until configured.

Provide explicit defaults with qualified expressions:

```swift
@GenerateStub
protocol ThemeService {
  @DefaultValue(Theme.system)
  var theme: Theme { get }

  @DefaultReturn(Theme.system)
  func resolvedTheme() -> Theme
}
```

Use `Theme.system`, not an unqualified `.system`, because attribute expressions do not have enough contextual type information.

### @GenerateSpy

Apply `@GenerateSpy` to create `Spy<Name>` with configurable results and ordered call recording:

```swift
@GenerateSpy
protocol ProfileService {
  func load() async throws -> [Profile]
  func save(_ profile: Profile) async throws
}

let spy = SpyProfileService()
spy.loadResult = .success([.preview])

_ = try await spy.load()
try await spy.save(.preview)

#expect(spy.loadCallCount == 1)
#expect(spy.saveCallCount == 1)
#expect(spy.calls.count == 2)
```

Depending on the protocol declaration, generated members include call counts, last received arguments, invocation histories, configurable return/error values and implementation closures, plus an ordered `Call` enum log. Add `extension SpyProfileService.Call: Equatable {}` when all parameter types are `Equatable` and you want direct equality assertions on `calls`. Use `StubSequence` (`Sendable` and `Equatable` when its value type is) inside a `@GenerateSpy` `<method>Implementation` closure (or a hand-written double) when successive calls should return a deterministic series of values.

The generated peer has the fixed name `Stub<Name>` or `Spy<Name>`. Generated member names retain their usual spelling when possible. If a protocol member or overload would make one invalid, the macro emits a warning and uses a deterministic fallback such as `fetchReturnValueGenerated` or `recordedCalls`.

Generation fails with an error and emits no peer when the macro cannot produce a complete conformance. Unsupported requirements include associated types, static or class members, subscripts, initialisers, variadic methods, effectful property accessors and unrecognised protocol members. These are current generated-API boundaries, not limitations of Swift itself.

Inherited protocols are unsupported because a peer macro cannot inspect their requirements. `AnyObject` is allowed because the generated peer is a class. Explicitly `@MainActor` protocols may inherit `Sendable` with or without the `.sendable` trait because the actor protects their mutable storage; other `Sendable` protocols require `.sendable`.

### Isolation

`VISORTestDoubles` does not impose MainActor-by-default. Generated peers compile
under the declaring target's concurrency settings and retain the protocol's
explicit isolation. Mark a UI-bound protocol `@MainActor`. With Swift 6.2's
`NonisolatedNonsendingByDefault`, an ordinary async requirement stays on its
caller's actor; add `@concurrent` only when the requirement must always use the
concurrent executor.

An ordinary generated double cannot safely satisfy an `@concurrent`
requirement because its mutable configuration and call history are not
synchronised. `@GenerateStub` and `@GenerateSpy` therefore diagnose such a
requirement and emit no peer. Select the `.sendable` trait to use the
synchronised renderer, which preserves `@concurrent` on the generated method.

### Sendable doubles

Opt into synchronised, checked `Sendable` generation when a double crosses isolation domains:

```swift
@GenerateSpy(.sendable)
nonisolated protocol AnalyticsService: Sendable {
  @concurrent
  func load(period: DateInterval) async throws -> Snapshot
}
```

For a nonisolated protocol, the generated double stores all mutable configuration and call history in one lock-backed value. User implementation closures run after its lock is released, so they may suspend or re-enter the double. For an explicitly `@MainActor` protocol, `.sendable` keeps `@MainActor` ownership instead of adding locks or nonisolated async witnesses, so actor-isolated properties and closures remain on `MainActor`.

The conformance is checked rather than `@unchecked`. On nonisolated `.sendable` doubles, every retained property, result, error, recorded argument, and implementation closure must therefore be `Sendable`. A generic argument constrained to `Sendable` can be retained through existential erasure; an unconstrained generic is supported only where the generated double does not retain it.

These concepts are independent:

| Concept | Meaning |
|---|---|
| `.sendable` | Gives the double checked `Sendable` conformance, using lock-backed storage for nonisolated protocols or retaining `@MainActor` isolation on explicitly `@MainActor` protocols |
| `nonisolated` | Keeps the declaration independent of a consumer target's default actor isolation |
| `@concurrent` | Gives an eligible async protocol requirement its declared execution behaviour |

The trait does not infer protocol isolation or add `@concurrent`. Unqualified `@GenerateStub` and `@GenerateSpy` generation keeps its ordinary unsynchronised behaviour.

## Previewing Content views

The View/Content split usually needs no service double at all:

```swift
extension ProfileViewModel.State {
  convenience init(previewName: String, previewEmail: String) {
    self.init()
    self[\.name] = previewName
    self[\.email] = previewEmail
  }
}

#Preview("Loaded") {
  ProfileContent(
    state: ProfileViewModel.State(
      previewName: "Alice",
      previewEmail: "alice@example.com"),
    send: .init { _ in nil })
}
```

Content views receive State and the action sender as plain inputs. Reserve generated doubles for preview or test code that intentionally exercises the integration-owning ViewModel or service boundary.
