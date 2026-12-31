# Migrating from VISOR 13 to 14

Keep one `@LazyViewModel` per component. The component can be a row, a section
or a whole screen. Write its prepared UI in `body`. VISOR creates the model
when SwiftUI mounts the component, then waits for the initial projections and
immediate reactions. The component's initialiser still takes ordinary inputs.

## Upgrade the package graph

Use a Swift 6.4 or later toolchain on developer machines and CI. The macros
require SwiftSyntax 604. Check that the other macros in the graph can resolve
the same version. This change does not raise the minimum OS versions or require
a change to the app's default actor isolation.

Migrate the app, local packages, shared UI and test targets together.
To try an unpublished checkout, use a relative dependency such as
`.package(path: "../VISOR")` and a local Swift package reference in Xcode.
Resolve all references, including those in shared packages, to the same
checkout. Regenerate the affected `Package.resolved` files. Check that no
remote VISOR pin remains in the local build. Keep local paths out of published
packages. When adopting a release, use its tag throughout the graph and resolve
again.

The four library products retain their existing responsibilities. Keep model
factories, routed factories, observation sources, `@StateBinding` declarations,
action handlers and effect owners in place.

## Move prepared content into body

A VISOR 13 component might look like this.

```swift
@LazyViewModel(SettingsViewModel.self)
struct SettingsRow: View {
  let caption: String

  func readyContent(
    state: SettingsViewModel.State,
    bindings: ViewModelBindings<SettingsViewModel>
  ) -> some View {
    Toggle(caption, isOn: bindings.isEnabled)
    Text(state.displayOnly)
  }

  var body: some View {
    content
      .navigationTitle("Settings")
      .toolbar {
        Button("Reset") { send(.enabledChanged(false)) }
          .disabled(state == nil)
      }
  }
}
```

In VISOR 14, delete `readyContent` and the generated `content` reference.
Use the normal shorthand getter. The macro supplies the view builder.

```swift
@LazyViewModel(SettingsViewModel.self)
struct SettingsRow: View {
  let caption: String

  var body: some View {
    Toggle(caption, isOn: bindings.isEnabled)
    Text(state.displayOnly)
  }

  private static let pendingContent = ProgressView("Preparing settings")
  private static let failureContent = ContentUnavailableView(
    "Settings unavailable", systemImage: "exclamationmark.triangle"
  )

  private func toolbar(_ status: Status) -> some ToolbarContent {
    ToolbarItem {
      Button("Reset") { status.send(.enabledChanged(false)) }
        .disabled(status.state == nil)
    }
  }
}
```

Apply the title to the mounted component at the call site. Keep supplying the
factory through the environment as before.

```swift
SettingsRow(caption: "Enabled")
  .navigationTitle("Settings")
```

Keep explicit `View` conformance and the usual memberwise or custom
initialiser. If you isolate the conformance itself, keep `@MainActor View`
or `@MainActor SwiftUI.View`. VISOR uses the same isolation for its generated
conformance. A public component can use `public var body: some View`.
Use a shorthand getter without an explicit `get` block. Remove any custom
`Body` alias. Rename stored inputs that clash with the generated names.

## Choose the right lifetime

| Where the code runs | What it can use |
|---|---|
| Initialiser and stored defaults | Caller inputs and local defaults |
| `pendingContent` and `failureContent` | Inputs and independent UI, such as a way to dismiss |
| `toolbar(_ status: Status)` | Optional `status.state` and guarded `status.send` |
| `body` and its private helpers | Non-optional `state`, `bindings`, `send` and `viewModel` |
| Parent or router | Navigation, presentations and work that must outlive prepared UI |

Declare the optional toolbar and placeholders inside the component struct.
The macro cannot see members in extensions. Use properties for `pendingContent`
and `failureContent`. The compiler diagnoses methods with these names.
Use `private func toolbar(_ status: Status)` for persistent controls.

A stored static placeholder suits fixed content. For modified or multi-view
placeholders, extract a dedicated concrete `View` type so SwiftUI gets its own
invalidation boundary and view-helper checks do not flag an opaque `some View`
property outside `body`.

```swift
private static let pendingContent = SettingsPendingView()

private struct SettingsPendingView: View {
  var body: some View {
    ProgressView().padding()
  }
}
```

When a placeholder depends on caller inputs, prefer a stored `private let`
holding a concrete `View` initialised in `init`, or a computed property when it
also reads local `@State` or `@Environment`. If a stored property holds a
modified view inline instead of a dedicated `View` type, give it an explicit
`: some View` type annotation so Swift accepts the initialiser.

The defaults are a transparent pending view and an unavailable message on
failure. An empty pending branch can leave SwiftUI without a child to start
preparation. Remove the override or return a real view in each branch.
Check `ViewThatFits` and sibling spacing in layouts with custom placeholders.

The toolbar stays mounted during preparation. Its state can also be absent
during a pause or after failure. Keep the items stable and change their
enablement. Keep dismissal available when the model cannot prepare. Preserve
any checks required for unsaved changes. A toolbar attached inside `body`
exists only while the prepared UI exists.

Keep model-dependent helpers private. A helper called from an initialiser,
placeholder or persistent toolbar still runs outside prepared content.
Pass children the fields and ordinary callbacks they need. Give an independent
child its own component when it owns a separate model.

```swift
Button("Reset") { [send] in
  send(.enabledChanged(false))
}
```

The sender follows the current readiness of this owner. It returns `nil` when
dispatch is unavailable and never queues a rejected action. A binding belongs
to one observation generation. A retained binding cannot write after that
generation ends, even after readiness returns. Use the supplied `bindings`
for controls. Avoid rebuilding them from `viewModel`.

## Keep behaviour in the model

Use actions for intent and keep decisions in the model. `ActionCompletion.wait()`
joins work that the model owns. Cancelling a waiter does not cancel that work.
When a SwiftUI task owns the operation, call an ordinary async model method
directly and let it cooperate with caller cancellation.

```swift
.task(id: documentID) { [viewModel, documentID] in
  await viewModel.loadPreview(for: documentID)
}
```

Check cancellation before committing a result after suspension. Direct model
methods do not have the sender's readiness check. Avoid retaining the entire
component in a long-lived callback. If an editor must survive a preparation
gap, keep the editor in a stable parent and pass a binding or callback to
the prepared child. Use the existing router for route-owned work.

Covering the component preserves its owner. Scene policies can pause
observation and withdraw prepared content. Resuming reconciles new snapshots
before restoring that content. A task inside the prepared subtree can end
during this gap. Dismissal or structural removal ends ownership when SwiftUI
releases the mounted host.

For a resource that belongs to the whole model ownership period, adopt
`ViewModelOwnerCleanup` only when synchronous final cleanup is needed.

```swift
extension EditorViewModel: ViewModelOwnerCleanup {
  func viewModelOwnerDidEnd() {
    previewSession.close()
  }
}
```

VISOR calls this main-actor method once per successful production claim,
after revoking dispatch and before it finishes joining observation. Another
owner must wait for release. Covering, pausing, observation failure alone and
rejected duplicate claims do not trigger final cleanup. The root task can
already be cancelled. Keep this method synchronous.

## Verify the migration

1. Search app, shared, preview and test targets for `readyContent` and old
   `content` references. Compile both Debug and Release with the new package.
2. Run `swift package visor-lint --idioms` from a consuming package. Pass app
   source directories as arguments when they sit outside that package.
   `removed-ready-content` identifies old methods. `early-lazy-access` extends
   the compiler checks to same-file extensions. `misplaced-lazy-presentation`
   flags hooks the macro cannot mount. Review `empty-pending-content` and
   `unguarded-lazy-bindings` before testing.
3. Check cold presentation, delayed and failed preparation, toolbar enablement,
   edits, keyboard focus and dismissal. Cover and reveal the destination,
   switch scenes, then remove and reopen it. Verify fresh data, rejected stale
   writes, caller cancellation and one cleanup per claimed owner.
4. Test callbacks again after changing parent inputs. Profile the real app
   before drawing conclusions about rendering cost. A child body count alone
   cannot establish frame time.

The [external SwiftUI fixture](Tests/Fixtures/V11RootGatewayExternalProof/Tests/RootGatewayMainActorTests/FlatComponentTests.swift)
shows public initialisers, bindings, a toolbar and both forms of explicit
`View` conformance in a consuming package.
