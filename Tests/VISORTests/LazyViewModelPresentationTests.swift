import Observation
import SwiftUI
import Testing
import VISORObservation
import VISORTesting
@testable import VISOR

// MARK: - PresentationModel

@MainActor
@Observable
@ViewModel
private final class PresentationModel {

  // MARK: Internal

  final class State {
    private(set) var enabled = false
    @Bound(source: \PresentationModel.source)
    private(set) var title = "Unprepared"
  }

  enum Action {
    @StateBinding(\State.enabled)
    case enabledChanged(Bool)
  }

  let source: ObservationSource<String>
  let preparation: ControllableOperation<Void, Never>

  @discardableResult
  func handle(_ action: Action) -> ActionCompletion {
    switch action {
    case .enabledChanged(let enabled): updateState(\.enabled, to: enabled)
    }
    return .completed
  }

  // MARK: Private

  @Reaction(source: \PresentationModel.source)
  private func prepare(_: String) async {
    await preparation.run(preparation.prepare())
  }
}

// MARK: - LazyViewModelPresentationTests

@Suite("Lazy view presentation", .serialized)
@MainActor
struct LazyViewModelPresentationTests {

  @Test(.timeLimit(.minutes(1)))
  func `Ready bindings stay one value for a generation and are replaced with its owner`() async throws {
    // Given
    let channel = ObservationChannel("Library")
    let preparation = ControllableOperation<Void, Never>()
    let model = PresentationModel(source: channel.source, preparation: preparation)
    let presentation = _LazyViewModelPresentation<PresentationModel>()
    _ = presentation.prepare(factory: PresentationModel.Factory { model }, router: nil)
    let firstReady = TestEventCounter()
    let firstOwner = _ViewModelObservationOwner<PresentationModel>(_visorDidBecomeReady: { firstReady.record() })
    presentation.owner = firstOwner
    let firstRoot = Task { await firstOwner._visorRun(viewModel: model) }
    try await preparation.waitUntilStarted()
    preparation.resolveAllInvocations(with: .success(()))
    try await firstReady.wait()

    // When
    let first = presentation.readyBindings(for: model)
    let repeated = presentation.readyBindings(for: model)
    first.enabled.wrappedValue = true

    // Then
    #expect(first._visorStorage === repeated._visorStorage)
    #expect(model.state.enabled)

    // When - a replacement owner reaches the generation count the first owner had
    firstRoot.cancel()
    await firstRoot.value
    let secondReady = TestEventCounter()
    let secondOwner = _ViewModelObservationOwner<PresentationModel>(_visorDidBecomeReady: { secondReady.record() })
    presentation.owner = secondOwner
    let secondRoot = Task { await secondOwner._visorRun(viewModel: model) }
    defer { secondRoot.cancel() }
    try await preparation.waitUntilStarted(count: 2)
    preparation.resolveAllInvocations(with: .success(()))
    try await secondReady.wait()
    let second = presentation.readyBindings(for: model)
    second.enabled.wrappedValue = false

    // Then
    #expect(secondOwner._visorGenerationCount == firstOwner._visorGenerationCount)
    #expect(second._visorStorage !== first._visorStorage)
    #expect(!model.state.enabled)

    // When - the first owner's bindings are written after the replacement
    first.enabled.wrappedValue = true

    // Then
    #expect(!model.state.enabled)
  }

  @Test
  func `Guarded bindings outlive their model without retaining it`() throws {
    // Given
    var model: PresentationModel? = PresentationModel(
      source: ObservationChannel("Library").source,
      preparation: ControllableOperation<Void, Never>(),
    )
    weak let retainedModel = model
    let binding = try #require(model?.bindings._visorGuarded { true }).enabled
    binding.wrappedValue = true
    let valueBeforeRelease = binding.wrappedValue

    // When
    model = nil
    binding.wrappedValue = false

    // Then
    #expect(valueBeforeRelease)
    #expect(retainedModel == nil)
    #expect(binding.wrappedValue)
  }

  @Test(.timeLimit(.minutes(1)))
  func `Retaining ready bindings does not retain its presentation`() async throws {
    // Given
    let channel = ObservationChannel("Library")
    let preparation = ControllableOperation<Void, Never>()
    let model = PresentationModel(source: channel.source, preparation: preparation)
    var presentation: _LazyViewModelPresentation<PresentationModel>? = _LazyViewModelPresentation()
    let retainedPresentation = { [weak presentation] in presentation }
    _ = presentation?.prepare(factory: PresentationModel.Factory { model }, router: nil)
    let ready = TestEventCounter()
    let owner = _ViewModelObservationOwner<PresentationModel>(_visorDidBecomeReady: { ready.record() })
    presentation?.owner = owner
    let root = Task { await owner._visorRun(viewModel: model) }
    defer { root.cancel() }
    try await preparation.waitUntilStarted()
    preparation.resolveAllInvocations(with: .success(()))
    try await ready.wait()
    let bindings = try #require(presentation?.readyBindings(for: model))

    // When
    presentation = nil
    bindings.enabled.wrappedValue = true

    // Then
    #expect(retainedPresentation() == nil)
    #expect(!model.state.enabled)

    root.cancel()
    await root.value
  }

  @Test
  func `Retaining an action sender does not retain its presentation`() {
    // Given
    var presentation: _LazyViewModelPresentation<PresentationModel>? = _LazyViewModelPresentation()
    let retainedPresentation = { [weak presentation] in presentation }
    let sender = presentation?._visorActionSender

    // When
    presentation = nil
    let completion = sender?(.enabledChanged(true))

    // Then
    #expect(retainedPresentation() == nil)
    #expect(completion == nil)
  }

  @Test(.timeLimit(.minutes(1)))
  func `State and actions become available together and are withdrawn before pause teardown`() async throws {
    // Given
    let channel = ObservationChannel("Library")
    let preparation = ControllableOperation<Void, Never>()
    let model = PresentationModel(source: channel.source, preparation: preparation)
    let presentation = _LazyViewModelPresentation<PresentationModel>()
    var creations = 0
    let factory = PresentationModel.Factory { creations += 1
      return model
    }
    let ready = TestEventCounter()
    let stopped = TestEventCounter()
    let owner = _ViewModelObservationOwner<PresentationModel>(
      _visorDidBecomeReady: { ready.record() },
      _visorDidStopGeneration: { stopped.record() },
    )

    // When
    let initialState = presentation._visorState(observationPolicy: .alwaysObserving, scenePhase: .active)
    let initialAction = presentation._visorActionSender(.enabledChanged(true))

    // Then
    #expect(initialState == nil)
    #expect(initialAction == nil)
    #expect(creations == 0)

    // When
    _ = presentation.prepare(factory: factory, router: nil)
    _ = presentation.prepare(factory: factory, router: nil)
    presentation.owner = owner
    let root = Task { await owner._visorRun(viewModel: model) }
    defer { root.cancel() }
    try await preparation.waitUntilStarted()

    // Then
    #expect(creations == 1)
    #expect(presentation._visorState(observationPolicy: .alwaysObserving, scenePhase: .active) == nil)
    #expect(presentation._visorActionSender(.enabledChanged(true)) == nil)
    #expect(!model.state.enabled)

    // When
    preparation.resolveAllInvocations(with: .success(()))
    try await ready.wait()
    let completion = presentation._visorActionSender(.enabledChanged(true))
    await completion?.wait()
    let oldBindings = presentation.readyBindings(for: model)

    // Then
    #expect(completion != nil)
    #expect(presentation._visorState(observationPolicy: .alwaysObserving, scenePhase: .active)?.title == "Library")
    #expect(model.state.enabled)
    #expect(presentation._visorState(observationPolicy: .pauseWhenInactive, scenePhase: .inactive) == nil)

    // When - the policy pauses content before the owner has been told
    presentation._visorPolicyIsEnabled = false
    let policyPausedAction = presentation._visorActionSender(.enabledChanged(false))
    oldBindings.enabled.wrappedValue = false
    presentation._visorPolicyIsEnabled = true

    // Then
    #expect(policyPausedAction == nil)
    #expect(model.state.enabled)

    // When
    owner._visorSetEnabled(false)
    oldBindings.enabled.wrappedValue = false
    let pausedAction = presentation._visorActionSender(.enabledChanged(false))

    // Then
    #expect(pausedAction == nil)
    #expect(presentation._visorState(observationPolicy: .alwaysObserving, scenePhase: .active) == nil)
    #expect(model.state.enabled)

    // When
    try await stopped.wait()
    // A paused owner retains its lease even though it cannot expose content.
    let unrelatedOwner = _ViewModelObservationOwner<PresentationModel>()
    presentation.owner = unrelatedOwner
    presentation.restoreOwner(owner, isEnabled: true)

    // Then
    #expect(presentation.owner === owner)
    #expect(!owner._visorIsReady)

    // When
    try await preparation.waitUntilStarted(count: 2)
    preparation.resolveAllInvocations(with: .success(()))
    try await ready.wait(untilEventCount: 2)
    oldBindings.enabled.wrappedValue = false

    // Then
    #expect(model.state.enabled)

    // When
    presentation.readyBindings(for: model).enabled.wrappedValue = false
    root.cancel()
    await root.value

    // Then
    #expect(!model.state.enabled)
    #expect(presentation._visorState(observationPolicy: .alwaysObserving, scenePhase: .active) == nil)
    #expect(presentation._visorActionSender(.enabledChanged(true)) == nil)
  }

  @Test(.timeLimit(.minutes(1)))
  func `Infrastructure failure withdraws presentation state and action admission`() async throws {
    // Given
    let channel = ObservationChannel("Library")
    let preparation = ControllableOperation<Void, Never>()
    let model = PresentationModel(source: channel.source, preparation: preparation)
    let presentation = _LazyViewModelPresentation<PresentationModel>()
    _ = presentation.prepare(factory: PresentationModel.Factory { model }, router: nil)
    let failed = TestEventCounter()
    let ready = TestEventCounter()
    let owner = _ViewModelObservationOwner<PresentationModel>(
      _visorDidBecomeReady: { ready.record() },
      _visorDidFail: { _ in failed.record() },
    )
    presentation.owner = owner
    let root = Task { await owner._visorRun(viewModel: model) }
    defer { root.cancel() }
    try await preparation.waitUntilStarted()
    preparation.resolveAllInvocations(with: .success(()))
    try await ready.wait()
    let bindings = presentation.readyBindings(for: model)

    // When
    channel._visorTerminate()
    try await failed.wait()
    bindings.enabled.wrappedValue = true

    // Then
    #expect(presentation._visorState(observationPolicy: .alwaysObserving, scenePhase: .active) == nil)
    #expect(presentation._visorActionSender(.enabledChanged(true)) == nil)
    #expect(!model.state.enabled)
    #expect(owner._visorFailure != nil)

    // When - reappearance must preserve a terminal failure in the current epoch.
    let failure = owner._visorFailure
    presentation.owner = nil
    presentation.restoreOwner(owner, isEnabled: true)

    // Then
    #expect(presentation.owner === owner)
    #expect(owner._visorFailure == failure)
    #expect(owner._visorGenerationCount == 1)
    #expect(presentation._visorState(observationPolicy: .alwaysObserving, scenePhase: .active) == nil)
    root.cancel()
    await root.value
  }

  @Test(.timeLimit(.minutes(1)))
  func `Releasing and released owners cannot displace the current presentation`() async throws {
    // Given
    let channel = ObservationChannel("Tracking")
    let preparation = ControllableOperation<Void, Never>()
    let model = PresentationModel(source: channel.source, preparation: preparation)
    let presentation = _LazyViewModelPresentation<PresentationModel>()
    _ = presentation.prepare(factory: PresentationModel.Factory { model }, router: nil)
    let ready = TestEventCounter()
    let originalOwner = _ViewModelObservationOwner<PresentationModel>(
      _visorDidBecomeReady: ready.record
    )
    presentation.owner = originalOwner
    let originalRoot = Task { await originalOwner._visorRun(viewModel: model) }
    defer { originalRoot.cancel() }
    try await preparation.waitUntilStarted()
    preparation.resolveAllInvocations(with: .success(()))
    try await ready.wait()
    let replacementOwner = _ViewModelObservationOwner<PresentationModel>(
      _visorDidBecomeReady: ready.record
    )

    // When - cancellation revokes the lease before MainActor teardown can run.
    originalRoot.cancel()
    presentation.owner = replacementOwner
    presentation.restoreOwner(originalOwner, isEnabled: true)

    // Then
    #expect(presentation.owner === replacementOwner)
    #expect(presentation._visorState(observationPolicy: .alwaysObserving, scenePhase: .active) == nil)

    // When - a replacement becomes ready after the old root has joined.
    await originalRoot.value
    let replacementRoot = Task { await replacementOwner._visorRun(viewModel: model) }
    defer { replacementRoot.cancel() }
    try await preparation.waitUntilStarted(count: 2)
    preparation.resolveAllInvocations(with: .success(()))
    try await ready.wait(untilEventCount: 2)
    presentation.restoreOwner(originalOwner, isEnabled: false)

    // Then
    #expect(presentation.owner === replacementOwner)
    #expect(presentation._visorState(observationPolicy: .alwaysObserving, scenePhase: .active)?.title == "Tracking")
    #expect(presentation._visorActionSender(.enabledChanged(true)) != nil)
    #expect(model.state.enabled)
    #expect(originalOwner._visorGenerationCount == 1)
    #expect(replacementOwner._visorGenerationCount == 1)

    // When
    replacementRoot.cancel()
    await replacementRoot.value

    // Then
    #expect(!model._visorObservationOwnership._visorIsActionable(ownerID: ObjectIdentifier(replacementOwner)))
  }

}

#if os(macOS)
import AppKit

@MainActor
private struct PresentationProbe: NSViewRepresentable {
  let title: String?
  let report: (String?) -> Void

  func makeNSView(context _: Context) -> NSView {
    report(title)
    return NSView()
  }

  /// SwiftUI can update the outgoing branch after it mounts the next one.
  /// This probe reports the initial title of each newly mounted branch.
  func updateNSView(_: NSView, context _: Context) { }
}

@MainActor
@LazyViewModel(PresentationModel.self)
private struct PresentationScreen: View {

  // MARK: Internal

  let shell: (String?) -> Void
  let pending: () -> Void
  let ready: () -> Void
  let failed: () -> Void

  var pendingContent: some View {
    Text("Preparing")
      .background(PresentationProbe(title: nil) { title in
        shell(title)
        pending()
      })
  }

  var failureContent: some View {
    Text("Unavailable")
      .background(PresentationProbe(title: nil) { title in
        shell(title)
        failed()
      })
  }

  var body: some View {
    Text(viewModel.state.title)
      .navigationTitle(state.title)
      .background(PresentationProbe(title: state.title) { title in
        shell(title)
        ready()
      })
  }

  // MARK: Private

  private func toolbar(_ status: Status) -> some ToolbarContent {
    ToolbarItem {
      Button("Enable") { status.send(.enabledChanged(true)) }
        .disabled(status.state == nil)
    }
  }

}

extension LazyViewModelPresentationTests {
  @Test(.timeLimit(.minutes(1)))
  func `The presentation renders pending content before creation and switches to failure after termination`() async throws {
    // Given
    let channel = ObservationChannel("Prepared library")
    let preparation = ControllableOperation<Void, Never>()
    var creations = 0
    var firstRenderCreations: Int?
    var titles = [String?]()
    var pendingRendered = false
    let ready = TestEventCounter()
    let failed = TestEventCounter()
    var screenCreations = 0
    func makeScreen() -> some View {
      screenCreations += 1
      return PresentationScreen(
        shell: { title in
          if firstRenderCreations == nil { firstRenderCreations = creations }
          titles.append(title)
        },
        pending: { pendingRendered = true },
        ready: ready.record,
        failed: failed.record,
      )
      .environment(PresentationModel.Factory {
        creations += 1
        return PresentationModel(source: channel.source, preparation: preparation)
      })
    }
    let view = NSHostingView(rootView: AnyView(makeScreen()))
    view.frame = NSRect(x: 0, y: 0, width: 320, height: 240)
    defer {
      view.rootView = AnyView(EmptyView())
      view.layoutSubtreeIfNeeded()
    }

    // When
    view.layoutSubtreeIfNeeded()
    try await preparation.waitUntilStarted()

    // Then
    #expect(firstRenderCreations == 0)
    #expect(creations == 1)
    #expect(pendingRendered)
    #expect(!titles.isEmpty)
    #expect(titles.allSatisfy { $0 == nil })
    #expect(ready.count == 0)

    // When
    preparation.resolveAllInvocations(with: .success(()))
    try await ready.wait()
    view.layoutSubtreeIfNeeded()

    // Then
    #expect(titles.last == "Prepared library")
    #expect(creations == 1)

    // When - fresh view values keep the installed State storage
    for _ in 0..<10 {
      view.rootView = AnyView(makeScreen())
      view.layoutSubtreeIfNeeded()
    }

    // Then
    #expect(screenCreations == 11)
    #expect(titles.last == "Prepared library")
    #expect(creations == 1)

    // When
    channel._visorTerminate()
    try await failed.wait()
    view.layoutSubtreeIfNeeded()

    // Then
    #expect(titles.last.map { $0 == nil } == true)
    #expect(creations == 1)
  }
}
#endif

#if os(macOS)
extension LazyViewModelPresentationTests {
  @Test(.timeLimit(.minutes(1)))
  func `Reappearing content restores only the current observation owner`() async throws {
    // Given
    let channel = ObservationChannel("Tracking")
    let preparation = ControllableOperation<Void, Never>()
    let model = PresentationModel(source: channel.source, preparation: preparation)
    let presentation = _LazyViewModelPresentation<PresentationModel>()
    let appeared = TestEventCounter()
    let disappeared = TestEventCounter()
    let failed = TestEventCounter()
    let transientAppeared = TestEventCounter()
    var creations = 0
    let content = _visorLazyViewModelContent(
      presentation: presentation,
      observationPolicy: .alwaysObserving,
      pending: { Text("Preparing") },
      failure: { Text("Unavailable").onAppear(perform: failed.record) },
      ready: { model, _ in
        Text(model.state.title)
          .onAppear(perform: appeared.record)
          .onDisappear(perform: disappeared.record)
      },
    )
    .environment(PresentationModel.Factory {
      creations += 1
      return model
    })
    let retained = NSHostingView(rootView: AnyView(content))
    retained.frame = NSRect(x: 0, y: 0, width: 320, height: 240)
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: retained.frame,
      styleMask: [.titled],
      backing: .buffered,
      defer: false,
    )
    window.isReleasedWhenClosed = false
    window.contentView = retained
    window.orderFront(nil)
    defer {
      retained.rootView = AnyView(EmptyView())
      retained.layoutSubtreeIfNeeded()
      window.contentView = nil
      window.close()
    }
    retained.layoutSubtreeIfNeeded()
    try await preparation.waitUntilStarted()
    preparation.resolveAllInvocations(with: .success(()))
    try await appeared.wait()
    let originalOwner = try #require(presentation.owner)

    // When - a transient descendant mounts while the original tab remains retained.
    window.contentView = nil
    try await disappeared.wait()
    let transient = NSHostingView(rootView: AnyView(
      content.onAppear(perform: transientAppeared.record)
    ))
    transient.frame = retained.frame
    window.contentView = transient
    transient.layoutSubtreeIfNeeded()
    try await failed.wait()
    let rejectedOwner = try #require(presentation.owner)

    // Then
    #expect(presentation.owner !== originalOwner)
    #expect(originalOwner._visorIsReady)

    // When - returning to the original structural identity must restore its owner.
    window.contentView = retained
    retained.layoutSubtreeIfNeeded()
    try await appeared.wait(untilEventCount: 2)

    // Then
    #expect(presentation.owner === originalOwner)
    #expect(presentation._visorState(observationPolicy: .alwaysObserving, scenePhase: .active)?.title == "Tracking")
    #expect(presentation._visorActionSender(.enabledChanged(true)) != nil)
    #expect(model.state.enabled)
    #expect(presentation.model === model)
    #expect(creations == 1)
    #expect(originalOwner._visorGenerationCount == 1)

    // When - a rejected host returns after the legitimate owner has recovered.
    window.contentView = transient
    transient.layoutSubtreeIfNeeded()
    try await transientAppeared.wait(untilEventCount: 2)

    // Then
    #expect(rejectedOwner._visorFailure == .duplicateOwner)
    #expect(presentation.owner === originalOwner)
    #expect(presentation._visorState(observationPolicy: .alwaysObserving, scenePhase: .active)?.title == "Tracking")
    #expect(presentation._visorActionSender(.enabledChanged(false)) != nil)
    #expect(!model.state.enabled)
    #expect(creations == 1)
    #expect(originalOwner._visorGenerationCount == 1)
  }

  @Test(.timeLimit(.minutes(1)))
  func `Stored ready bindings reject writes while a pausing policy withdraws content`() async throws {
    // Given
    let channel = ObservationChannel("Ready")
    let preparation = ControllableOperation<Void, Never>()
    let model = PresentationModel(source: channel.source, preparation: preparation)
    let phase = PauseBindingsScenePhase()
    let capture = PauseBindingsCapture()
    let hostingView = NSHostingView(rootView: PauseBindingsHost(phase: phase, capture: capture)
      .environment(PresentationModel.Factory { model }))
    hostingView.frame = NSRect(x: 0, y: 0, width: 320, height: 200)
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: hostingView.frame,
      styleMask: [.titled],
      backing: .buffered,
      defer: false,
    )
    window.isReleasedWhenClosed = false
    window.contentView = hostingView
    window.orderFront(nil)
    defer {
      window.contentView = nil
      window.close()
    }
    hostingView.layoutSubtreeIfNeeded()
    try await preparation.waitUntilStarted()
    preparation.resolveAllInvocations(with: .success(()))
    try await capture.appeared.wait()
    let firstBindings = try #require(capture.bindings.first)

    // When
    firstBindings.enabled.wrappedValue = true

    // Then
    #expect(model.state.enabled)

    // When - the scene moves to the background and the stored binding writes during that transition
    phase.value = .background
    hostingView.layoutSubtreeIfNeeded()
    try await capture.wroteOnBackground.wait()
    firstBindings.enabled.wrappedValue = false

    // Then
    #expect(model.state.enabled)

    // When - the scene returns and prepares a new observation generation
    phase.value = .active
    hostingView.layoutSubtreeIfNeeded()
    try await preparation.waitUntilStarted(count: 2)
    preparation.resolveAllInvocations(with: .success(()))
    try await capture.appeared.wait(untilEventCount: 2)
    let secondBindings = try #require(capture.bindings.last)
    firstBindings.enabled.wrappedValue = false

    // Then - the previous generation's bindings stay rejected
    #expect(model.state.enabled)

    // When - the new generation's bindings write
    secondBindings.enabled.wrappedValue = false

    // Then
    #expect(!model.state.enabled)
  }
}

// MARK: - PauseBindingsScenePhase

@MainActor
@Observable
private final class PauseBindingsScenePhase {
  var value = ScenePhase.active
}

// MARK: - PauseBindingsCapture

@MainActor
private final class PauseBindingsCapture {
  let appeared = TestEventCounter()
  let wroteOnBackground = TestEventCounter()
  private(set) var bindings = [ViewModelBindings<PresentationModel>]()

  func record(_ value: ViewModelBindings<PresentationModel>) {
    bindings.append(value)
    appeared.record()
  }

  func writeDuringBackgroundTransition() {
    bindings.last?.enabled.wrappedValue = false
    wroteOnBackground.record()
  }
}

// MARK: - PauseBindingsHost

private struct PauseBindingsHost: View {
  let phase: PauseBindingsScenePhase
  let capture: PauseBindingsCapture

  var body: some View {
    PauseBindingsBranch(isShown: true) {
      PauseBindingsScreen(capture: capture)
    }
    .environment(\.scenePhase, phase.value)
    .onChange(of: phase.value) { _, phase in
      guard phase == .background else { return }
      capture.writeDuringBackgroundTransition()
    }
  }
}

// MARK: - PauseBindingsScreen

@LazyViewModel(PresentationModel.self, observationPolicy: .pauseInBackground)
private struct PauseBindingsScreen: View {
  let capture: PauseBindingsCapture

  var body: some View {
    Text(state.title)
      .onAppear { capture.record(bindings) }
  }
}

// MARK: - PauseBindingsBranch

private struct PauseBindingsBranch<Content: View>: View {
  let isShown: Bool
  @ViewBuilder let content: () -> Content

  var body: some View {
    if isShown {
      content()
    } else {
      Text("Hidden")
    }
  }
}
#endif
