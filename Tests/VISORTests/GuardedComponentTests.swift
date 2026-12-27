#if os(macOS)
import AppKit
import Observation
import SwiftUI
import Testing
import VISOR
import VISORObservation
import VISORTesting

// MARK: - ScreenModel

@MainActor
@Observable
@ViewModel
private final class ScreenModel {

  // MARK: Internal

  final class State {
    @Bound(source: \ScreenModel.source)
    private(set) var name = "Unprepared"
    private(set) var saved = false
    private(set) var requestError: String?
  }

  enum Action {
    @StateBinding(\State.saved) case save(Bool)
    case requestFailed
  }

  let source: ObservationSource<String>
  let preparation: Preparation

  @discardableResult
  func handle(_ action: Action) -> ActionCompletion {
    switch action {
    case .save(let value): updateState(\.saved, to: value)
    case .requestFailed: updateState(\.requestError, to: "Try again")
    }
    return .completed
  }

  // MARK: Private

  @Reaction(source: \ScreenModel.source)
  private func prepare(_: String) async {
    await preparation.run()
  }

}

// MARK: - Preparation

@MainActor
private final class Preparation {

  // MARK: Internal

  let operation = ControllableOperation<Void, Never>()

  var startedCount: Int {
    operation.startedCount
  }

  func run() async {
    let invocation = operation.prepare()
    pending = invocation
    await operation.run(invocation, onCancellation: .success(()))
  }

  func release() throws {
    let invocation = try #require(pending)
    pending = nil
    operation.resolve(invocation, with: .success(()))
  }

  // MARK: Private

  private var pending: ControllableOperation<Void, Never>.Invocation<Void>?

}

// MARK: - Capture

@MainActor
private final class Capture {
  struct Prepared {
    let identity: UUID
    let name: String
    let saved: Binding<Bool>
    let send: ScreenModel.ActionSender
  }

  let channel = ObservationChannel("First")
  let gate = Preparation()
  var models = [ScreenModel]()
  var inputs = [Prepared]()
  var modelIDs = [ObjectIdentifier]()
  var toolbars = [LazyViewModelStatus<ScreenModel>]()
  var displayedErrors = [String]()
  var pending = 0
  var failures = 0
  var fallback = 0
  var drafts = [String]()
  var owners = [UUID]()
  var snapshots = [String]()
  var edit: Binding<String>?
  var toggle: (() -> Void)?
  var tasksStarted = 0
  var tasksCancelled = 0

  func make() -> ScreenModel {
    let model = ScreenModel(source: channel.source, preparation: gate)
    models.append(model)
    return model
  }
}

// MARK: - Phase

extension EnvironmentValues {
  @Entry fileprivate var proofCapture: Capture? = nil
}

private struct Phase: View {
  let failed: Bool

  var body: some View {
    Text(failed ? "Unavailable" : "Preparing")
      .onAppear {
        if failed { capture?.failures += 1 }
        else { capture?.pending += 1 }
      }
  }

  @Environment(\.proofCapture) private var capture

}

private struct IdentityProbe: View {
  let value: Binding<Bool>
  let label: String
  let record: (UUID) -> Void

  var body: some View {
    Toggle(label, isOn: value)
      .onAppear { record(identity) }
  }

  @State private var identity = UUID()

}

// MARK: - Writable

@LazyViewModel(ScreenModel.self, observationPolicy: .pauseInBackground)
private struct Writable: View {

  // MARK: Internal

  let events: Capture

  var pendingContent: some View {
    Phase(failed: false)
  }

  var failureContent: some View {
    Phase(failed: true)
  }

  var body: some View {
    IdentityProbe(value: bindings.saved, label: title, record: record)
      .task {
        events.tasksStarted += 1
        do {
          try await Task.sleep(for: .seconds(60))
        } catch is CancellationError {
          events.tasksCancelled += 1
        } catch {
          Issue.record(error)
        }
      }
  }

  // MARK: Private

  @State private var identity = UUID()
  @State private var draft = ""

  private var title: String {
    state.name
  }

  private func record(_ childID: UUID) {
    events.modelIDs.append(ObjectIdentifier(viewModel))
    events.owners.append(identity)
    events.drafts.append(draft)
    draft = "Edited"
    events.inputs.append(.init(identity: childID, name: title, saved: bindings.saved, send: send))
  }
}

// MARK: - PhasedEditor

@LazyViewModel(ScreenModel.self, observationPolicy: .pauseInBackground)
private struct PhasedEditor: View {

  // MARK: Internal

  let events: Capture

  var body: some View {
    Toggle(state.name, isOn: bindings.saved)
      .onAppear { events.modelIDs.append(ObjectIdentifier(viewModel)) }
    if let message = state.requestError {
      Text(message).onAppear { events.displayedErrors.append(message) }
    }
    Button("Save") { send(.save(true)) }
  }

  // MARK: Private

  private static let pendingContent = Phase(failed: false)
  private static let failureContent = Phase(failed: true)

  private func toolbar(_ status: Status) -> some ToolbarContent {
    let title = events.toolbarTitle(status)
    ToolbarItem {
      Button(title) { status.send(.save(true)) }
        .disabled(status.state == nil)
    }
  }
}

extension Capture {
  func toolbarTitle(_ status: LazyViewModelStatus<ScreenModel>) -> String {
    toolbars.append(status)
    return status.state?.name ?? "Preparing"
  }
}

// MARK: - TwoRows

@LazyViewModel(ScreenModel.self)
private struct TwoRows: SwiftUI.View {
  let events: Capture

  var pendingContent: some View {
    Color.clear.frame(width: 10, height: 59)
  }

  var body: some View {
    Color.blue.frame(width: 10, height: 21)
      .onAppear { events.inputs.append(.init(identity: UUID(), name: state.name, saved: bindings.saved, send: send)) }
    Color.green.frame(width: 10, height: 31)
  }
}

// MARK: - Controls

@LazyViewModel(ScreenModel.self)
private struct Controls: View {
  let events: Capture
  @Binding var expanded: Bool

  var body: some View {
    Text(summary)
      .onChange(of: summary, initial: true) { _, value in
        events.snapshots.append(value)
        events.edit = $draft
        events.toggle = toggle
      }
  }

  @State private var draft = ""
  @Environment(\.locale) private var locale

  private var summary: String {
    [state.name, language, draft, expanded ? "open" : "closed"].joined(separator: "/")
  }

  private func toggle() {
    expanded.toggle()
  }
}

extension Controls {
  fileprivate var language: String {
    locale.identifier
  }
}

@LazyViewModel(ScreenModel.self)
private struct LocalChange: View {
  let events: Capture

  var body: some View {
    Text(label)
      .onChange(of: label, initial: true) { _, value in
        events.snapshots.append(value)
        events.toggle = { selected.toggle() }
      }
  }

  @State private var selected = false
}

extension LocalChange {
  fileprivate var label: String {
    selected ? "Selected" : "Idle"
  }
}

private struct ControlsParent: View {
  let events: Capture

  var body: some View {
    Controls(events: events, expanded: $expanded)
  }

  @State private var expanded = false
}

// MARK: - GuardedComponentTests

@MainActor
struct GuardedComponentTests {

  // MARK: Internal

  @Test(.timeLimit(.minutes(1)))
  func `The toolbar follows preparation and owner failure while request errors stay in the body`() async throws {
    let events = Capture()
    let root = NavigationStack {
      PhasedEditor(events: events)
    }
    .environment(\.proofCapture, events)
    .environment(\.scenePhase, .active)
    .environment(ScreenModel.Factory { events.make() })
    #expect(events.models.isEmpty)
    let view = mount(AnyView(root))
    defer { unmount(view) }
    try await settle(view) { events.pending > 0 && events.gate.startedCount == 1 && !events.toolbars.isEmpty }
    let pending = try #require(events.toolbars.last)
    #expect(pending.state == nil)
    #expect(pending.send(.save(true)) == nil)
    #expect(events.modelIDs.isEmpty)
    try events.gate.release()
    try await settle(view) { events.modelIDs.count == 1 && events.toolbars.last?.state != nil }
    let ready = try #require(events.toolbars.last)
    let model = try #require(events.models.first)
    #expect(ready.state === model.state)
    #expect(events.modelIDs == [ObjectIdentifier(model)])
    #expect(!model.state.saved)
    #expect(ready.send === pending.send)
    #expect(ready.send(.requestFailed) != nil)
    try await settle(view) { events.displayedErrors == ["Try again"] }
    #expect(events.failures == 0)
    #expect(ready.send(.save(true)) != nil)
    #expect(model.state.saved)
    events.channel._visorTerminate()
    try await settle(view) { events.failures > 0 && events.toolbars.last?.state == nil }
    #expect(ready.send(.save(false)) == nil)
    #expect(model.state.saved)
    #expect(events.models.count == 1)
  }

  @Test(.timeLimit(.minutes(1)))
  func `A draft survives suspension and model bindings follow the prepared generation`() async throws {
    let events = Capture()
    func root(_ phase: ScenePhase) -> AnyView {
      AnyView(Writable(events: events).id(0)
        .environment(\.proofCapture, events)
        .environment(\.scenePhase, phase)
        .environment(ScreenModel.Factory { events.make() }))
    }

    let initial = root(.active)
    #expect(events.models.isEmpty)
    let view = mount(initial)
    defer { unmount(view) }
    try await settle(view) { events.gate.startedCount == 1 && events.pending > 0 }
    #expect(events.inputs.isEmpty)
    #expect(events.tasksStarted == 0)
    try events.gate.release()
    try await settle(view) { events.inputs.count == 1 && events.tasksStarted == 1 }
    let first = try #require(events.inputs.first)
    let model = try #require(events.models.first)
    #expect(events.modelIDs == [ObjectIdentifier(model)])
    #expect(first.name == "First")
    first.saved.wrappedValue = true
    #expect(model.state.saved)
    #expect(first.send(.save(false)) != nil)

    view.rootView = root(.background)
    try await settle(view) { events.channel.source._visorActiveSubscriptionCount == 0 && events.tasksCancelled == 1 }
    first.saved.wrappedValue = true
    #expect(!model.state.saved)
    #expect(first.send(.save(true)) == nil)
    events.channel.publish("Second")

    view.rootView = root(.active)
    try await settle(view) { events.gate.startedCount == 2 }
    #expect(events.tasksStarted == 1)
    #expect(first.send(.save(true)) == nil)
    try events.gate.release()
    try await settle(view) { events.inputs.count == 2 && events.tasksStarted == 2 }
    let second = try #require(events.inputs.last)
    #expect(first.send === second.send)
    #expect(events.models.count == 1)
    #expect(first.identity != second.identity)
    #expect(events.drafts == ["", "Edited"])
    #expect(Set(events.owners).count == 1)
    #expect(events.modelIDs == [ObjectIdentifier(model), ObjectIdentifier(model)])
    #expect(second.name == "Second")
    first.saved.wrappedValue = true
    #expect(!model.state.saved)
    second.saved.wrappedValue = true
    #expect(model.state.saved)

    events.channel._visorTerminate()
    try await settle(view) { events.failures > 0 && events.tasksCancelled == 2 }
    second.saved.wrappedValue = false
    #expect(model.state.saved)
    #expect(first.send(.save(false)) == nil)
    #expect(events.models.count == 1)
  }

  @Test(.timeLimit(.minutes(1)))
  func `The routed host keeps one owner until identity changes and releases it on removal`() async throws {
    let events = Capture()
    let router = Router<TestScene>()
    let factory = ScreenModel.Factory.routed { (received: Router<TestScene>) in
      #expect(received === router)
      return events.make()
    }
    func root(_ id: Int) -> AnyView {
      AnyView(RouterHost(
        router: router,
        pushContent: { _ in EmptyView() },
        sheetContent: { _ in EmptyView() },
        fullScreenContent: { _ in EmptyView() },
      ) {
        Writable(events: events)
          .id(id)
          .environment(\.scenePhase, .active)
          .environment(factory)
      })
    }

    let value = root(0)
    #expect(events.models.isEmpty)
    let view = mount(value)
    try await settle(view) { events.gate.startedCount == 1 }
    try events.gate.release()
    try await settle(view) { events.inputs.count == 1 }
    let first = try #require(events.inputs.first)
    for _ in 0..<10 {
      view.rootView = root(0)
      view.layoutSubtreeIfNeeded()
    }
    #expect(events.models.count == 1)
    #expect(events.inputs.count == 1)
    #expect(first.send(.save(true)) != nil)
    view.rootView = root(1)
    try await settle(view) { events.gate.startedCount == 2 }
    try events.gate.release()
    try await settle(view) { events.inputs.count == 2 }
    try await settle(view) { events.channel.source._visorActiveSubscriptionCount == 1 }
    let last = try #require(events.inputs.last)
    #expect(first.send !== last.send)
    #expect(Set(events.owners).count == 2)
    #expect(events.drafts == ["", ""])
    #expect(events.models.count == 2)
    #expect(first.send(.save(false)) == nil)
    first.saved.wrappedValue = false
    #expect(events.models.first?.state.saved == true)
    unmount(view)
    try await settle(view) { events.channel.source._visorActiveSubscriptionCount == 0 }
    #expect(last.send(.save(true)) == nil)
    last.saved.wrappedValue = true
    #expect(events.models.last?.state.saved == false)
  }

  @Test(.timeLimit(.minutes(1)), arguments: [92, 93])
  func `Only a selected layout starts a model and its two ready rows remain siblings`(height: Int) async throws {
    let events = Capture()
    let root = ViewThatFits(in: .vertical) {
      VStack(spacing: 7) {
        Color.red.frame(width: 10, height: 10)
        TwoRows(events: events).id(0)
        Color.orange.frame(width: 10, height: 10)
      }
      .fixedSize()
      Color.yellow.frame(width: 10, height: 10).onAppear { events.fallback += 1 }
    }
    .frame(width: 200, height: CGFloat(height))
    .environment(ScreenModel.Factory { events.make() })
    let view = mount(AnyView(root))
    defer { unmount(view) }
    if height == 92 {
      try await settle(view) { events.fallback == 1 }
      try await Task.sleep(for: .milliseconds(120))
      #expect(events.models.isEmpty)
      #expect(events.inputs.isEmpty)
    } else {
      try await settle(view) { events.gate.startedCount == 1 }
      try events.gate.release()
      try await settle(view) { events.inputs.count == 1 }
      #expect(events.models.count == 1)
      #expect(events.fallback == 0)
    }
  }

  @Test(.timeLimit(.minutes(1)))
  func `The child edits local and parent bindings and follows the environment`() async throws {
    let events = Capture()
    func root(_ locale: String) -> AnyView {
      AnyView(ControlsParent(events: events)
        .environment(\.locale, Locale(identifier: locale))
        .environment(ScreenModel.Factory { events.make() }))
    }
    let view = mount(root("en_AU"))
    defer {
      events.edit = nil
      events.toggle = nil
      unmount(view)
    }

    try await settle(view) { events.gate.startedCount == 1 }
    try events.gate.release()
    try await settle(view) { events.snapshots.last == "First/en_AU//closed" }
    let draft = try #require(events.edit)
    draft.wrappedValue = "Note"
    try await settle(view) { events.snapshots.last == "First/en_AU/Note/closed" }
    let toggle = try #require(events.toggle)
    toggle()
    try await settle(view) { events.snapshots.last == "First/en_AU/Note/open" }
    view.rootView = root("fr_FR")
    try await settle(view) { events.snapshots.last == "First/fr_FR/Note/open" }
    events.channel.publish("Second")
    try await settle(view) { events.snapshots.last == "Second/fr_FR/Note/open" }
    #expect(events.models.count == 1)
  }

  @Test(.timeLimit(.minutes(1)))
  func `The child observes local state through an extension without a projected binding`() async throws {
    let events = Capture()
    let view = mount(AnyView(LocalChange(events: events)
        .environment(ScreenModel.Factory { events.make() })))
    defer {
      events.toggle = nil
      unmount(view)
    }

    try await settle(view) { events.gate.startedCount == 1 }
    try events.gate.release()
    try await settle(view) { events.snapshots == ["Idle"] }
    let toggle = try #require(events.toggle)
    toggle()
    try await settle(view) { events.snapshots == ["Idle", "Selected"] }
    toggle()
    try await settle(view) { events.snapshots == ["Idle", "Selected", "Idle"] }
    #expect(events.models.count == 1)
  }

  // MARK: Private

  private func mount(_ root: AnyView) -> NSHostingView<AnyView> {
    let view = NSHostingView(rootView: root)
    view.frame = NSRect(x: 0, y: 0, width: 320, height: 200)
    return view
  }

  private func unmount(_ view: NSHostingView<AnyView>) {
    view.rootView = AnyView(EmptyView())
    view.layoutSubtreeIfNeeded()
  }

  private func settle(
    _ view: NSHostingView<AnyView>,
    at location: SourceLocation = #_sourceLocation,
    until condition: () -> Bool,
  ) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition(), ContinuousClock.now < deadline {
      view.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(15))
    }
    try #require(condition(), sourceLocation: location)
  }
}
#endif
