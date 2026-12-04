import Observation
import SwiftUI
import Testing
import VISORObservation
import VISORTesting
@testable import VISOR

#if canImport(AppKit)
import AppKit
#endif

// MARK: - SenderModel

@MainActor
@Observable
@ViewModel
private final class SenderModel {
  final class State {
    private(set) var count = 0
  }

  enum Action {
    case increment
  }

  @discardableResult
  func handle(_ action: Action) -> ActionCompletion {
    switch action {
    case .increment: updateState(\.count, to: state.count + 1)
    }
    return .completed
  }
}

// MARK: - SenderCapture

@MainActor
private final class SenderCapture {
  let appeared = TestEventCounter()
  private(set) var senders = [SenderModel.ActionSender]()

  func record(_ sender: SenderModel.ActionSender) {
    senders.append(sender)
    appeared.record()
  }
}

// MARK: - SenderScreen

@LazyViewModel(SenderModel.self)
private struct SenderScreen: View {
  let capture: SenderCapture

  func readyContent(state: SenderModel.State) -> some View {
    SenderRow(count: state.count, capture: capture, send: send)
  }
}

// MARK: - SenderRow

/// A descendant that is given no model and no closure.
private struct SenderRow: View {
  let count: Int
  let capture: SenderCapture
  let send: SenderModel.ActionSender

  var body: some View {
    Text("Count \(count)")
      .onAppear { capture.record(send) }
      .onChange(of: count) { capture.record(send) }
  }
}

// MARK: - PauseModel

/// Source-backed, so its observation has a generation to pause and resume.
@MainActor
@Observable
@ViewModel
private final class PauseModel {
  final class State {
    private(set) var count = 0
    @Bound(source: \PauseModel.title)
    private(set) var title = "Unprepared"
  }

  enum Action {
    case increment
  }

  let title: ObservationSource<String>

  @discardableResult
  func handle(_ action: Action) -> ActionCompletion {
    switch action {
    case .increment: updateState(\.count, to: state.count + 1)
    }
    return .completed
  }
}

// MARK: - PauseScenePhase

@MainActor
@Observable
private final class PauseScenePhase {
  var value = ScenePhase.active
}

// MARK: - PauseCapture

@MainActor
private final class PauseCapture {
  let appeared = TestEventCounter()
  let sentOnBackground = TestEventCounter()
  private(set) var senders = [PauseModel.ActionSender]()
  private(set) var backgroundCompletions = [ActionCompletion?]()

  func record(_ sender: PauseModel.ActionSender) {
    senders.append(sender)
    appeared.record()
  }

  func recordBackground(_ completion: ActionCompletion?) {
    backgroundCompletions.append(completion)
    sentOnBackground.record()
  }
}

// MARK: - PauseHost

private struct PauseHost: View {
  let phase: PauseScenePhase
  let capture: PauseCapture

  var body: some View {
    PauseScreen(capture: capture)
      .environment(\.scenePhase, phase.value)
  }
}

// MARK: - PauseScreen

/// Forwards the scene phase as an action, as a view may for a framework-only
/// input. With its content in a child view's conditional branch, this view's
/// `onChange` runs before the content view has told the owner to pause, so only
/// the policy state the content view recorded rejects the action.
@LazyViewModel(PauseModel.self, observationPolicy: .pauseInBackground)
private struct PauseScreen: View {

  // MARK: Internal

  let capture: PauseCapture

  var body: some View {
    PauseBranch(isShown: true) { content }
      .onChange(of: scenePhase) { _, phase in
        guard phase == .background else { return }
        capture.recordBackground(send(.increment))
      }
  }

  func readyContent(state _: PauseModel.State) -> some View {
    Text("Ready")
      .onAppear { capture.record(send) }
  }

  // MARK: Private

  @Environment(\.scenePhase) private var scenePhase
}

// MARK: - PauseBranch

/// Places content in a conditional branch of a child view.
private struct PauseBranch<Content: View>: View {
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

// MARK: - SkipDriver

@MainActor
@Observable
private final class SkipDriver {
  var tick = 0
}

// MARK: - SkipCounts

@MainActor
private final class SkipCounts {
  let tickRowEvaluated = TestEventCounter()
  var closureRowEvaluations = 0
  var senderRowEvaluations = 0
}

// MARK: - SkipHost

private struct SkipHost: View {
  let driver: SkipDriver
  let counts: SkipCounts

  var body: some View {
    SkipScreen(tick: driver.tick, counts: counts)
  }
}

// MARK: - SkipScreen

/// One of this view's inputs changes with each tick, as a screen's inputs do.
@LazyViewModel(SenderModel.self)
private struct SkipScreen: View {
  let tick: Int
  let counts: SkipCounts

  func readyContent(state _: SenderModel.State) -> some View {
    VStack {
      SkipTickRow(tick: tick, counts: counts)
      SkipClosureRow(counts: counts, onAction: { send($0) })
      SkipSenderRow(counts: counts, send: send)
    }
  }
}

// MARK: - SkipTickRow

/// Control: its input changes with each tick, so SwiftUI must evaluate it again.
private struct SkipTickRow: View {
  let tick: Int
  let counts: SkipCounts

  var body: some View {
    let _ = counts.tickRowEvaluated.record()
    Text("Tick \(tick)")
  }
}

// MARK: - SkipClosureRow

/// Control: its closure captures the screen, whose input changed.
private struct SkipClosureRow: View {
  let counts: SkipCounts
  let onAction: (SenderModel.Action) -> Void

  var body: some View {
    let _ = counts.closureRowEvaluations += 1
    Text("Closure")
  }
}

// MARK: - SkipSenderRow

private struct SkipSenderRow: View {
  let counts: SkipCounts
  let send: SenderModel.ActionSender

  var body: some View {
    let _ = counts.senderRowEvaluations += 1
    Text("Sender")
  }
}

// MARK: - ViewModelActionSenderTests

@Suite("View model action sender")
@MainActor
struct ViewModelActionSenderTests {

  #if canImport(AppKit)
  @Test(.timeLimit(.minutes(1)))
  func `A descendant of ready content sends actions through the sender it is given`() async throws {
    // Given
    let model = SenderModel()
    let capture = SenderCapture()
    let hostingView = NSHostingView(rootView: SenderScreen(capture: capture)
      .environment(SenderModel.Factory { model }))
    hostingView.frame = NSRect(x: 0, y: 0, width: 320, height: 200)

    // When
    hostingView.layoutSubtreeIfNeeded()
    try await capture.appeared.wait()
    let sender = try #require(capture.senders.first)
    let completion = sender(.increment)
    await completion?.wait()

    // Then
    #expect(completion != nil)
    #expect(model.state.count == 1)

    // When - the content updates for the new count
    hostingView.layoutSubtreeIfNeeded()
    try await capture.appeared.wait(untilEventCount: 2)

    // Then - the row is given the same sender
    #expect(capture.senders.count == 2)
    #expect(capture.senders.last === sender)
  }

  @Test(.timeLimit(.minutes(1)))
  func `Actions are dropped while a pausing policy withdraws content and accepted again after it resumes`() async throws {
    // Given
    let model = PauseModel(title: ObservationChannel("Ready").source)
    let phase = PauseScenePhase()
    let capture = PauseCapture()
    let hostingView = NSHostingView(rootView: PauseHost(phase: phase, capture: capture)
      .environment(PauseModel.Factory { model }))
    hostingView.frame = NSRect(x: 0, y: 0, width: 320, height: 200)
    let window = NSWindow(contentRect: hostingView.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = hostingView
    window.orderFront(nil)
    defer {
      window.contentView = nil
      window.close()
    }
    hostingView.layoutSubtreeIfNeeded()
    try await capture.appeared.wait()
    let sender = try #require(capture.senders.first)

    // When
    let activeCompletion = sender(.increment)
    await activeCompletion?.wait()

    // Then
    #expect(activeCompletion != nil)
    #expect(model.state.count == 1)

    // When - the view forwards the phase change, and the stored sender is used afterwards
    phase.value = .background
    hostingView.layoutSubtreeIfNeeded()
    try await capture.sentOnBackground.wait()
    let pausedCompletion = sender(.increment)

    // Then
    #expect(capture.backgroundCompletions.count == 1)
    #expect(capture.backgroundCompletions.first.flatMap { $0 } == nil)
    #expect(pausedCompletion == nil)
    #expect(model.state.count == 1)

    // When - the scene returns and content is prepared again
    phase.value = .active
    hostingView.layoutSubtreeIfNeeded()
    try await capture.appeared.wait(untilEventCount: 2)
    let resumedCompletion = sender(.increment)
    await resumedCompletion?.wait()

    // Then - the same sender is handed out and accepts actions again
    #expect(capture.senders.last === sender)
    #expect(resumedCompletion != nil)
    #expect(model.state.count == 2)
  }

  @Test(.timeLimit(.minutes(1)))
  func `A row that stores the sender is skipped when its screen's inputs change, unlike a row that stores a closure`(
  ) async throws {
    // Given
    let driver = SkipDriver()
    let counts = SkipCounts()
    let hostingView = NSHostingView(rootView: SkipHost(driver: driver, counts: counts)
      .environment(SenderModel.Factory { SenderModel() }))
    hostingView.frame = NSRect(x: 0, y: 0, width: 320, height: 200)
    hostingView.layoutSubtreeIfNeeded()
    try await counts.tickRowEvaluated.wait()
    let initialClosureRowEvaluations = counts.closureRowEvaluations
    let initialSenderRowEvaluations = counts.senderRowEvaluations

    // When
    for rebuild in 1...3 {
      driver.tick += 1
      hostingView.layoutSubtreeIfNeeded()
      try await counts.tickRowEvaluated.wait(untilEventCount: rebuild + 1)
    }

    // Then
    #expect(counts.tickRowEvaluated.count == 4)
    #expect(initialClosureRowEvaluations == 1)
    #expect(counts.closureRowEvaluations == 4)
    #expect(initialSenderRowEvaluations == 1)
    #expect(counts.senderRowEvaluations == 1)
  }
  #endif

  @Test
  func `A presentation keeps one sender`() {
    // Given
    let presentation = _LazyViewModelPresentation<SenderModel>()

    // When
    let first = presentation._visorActionSender
    let second = presentation._visorActionSender

    // Then
    #expect(first === second)
  }

  @Test
  func `An action sent before the model is prepared is dropped`() {
    // Given
    let presentation = _LazyViewModelPresentation<SenderModel>()

    // When
    let completion = presentation._visorActionSender(.increment)

    // Then
    #expect(completion == nil)
  }

  @Test
  func `A sender made for a preview hands its actions to the closure`() {
    // Given
    var received = 0
    let sender = SenderModel.ActionSender { action in
      switch action {
      case .increment: received += 1
      }
      return .completed
    }

    // When
    let completion = sender(.increment)

    // Then
    #expect(completion != nil)
    #expect(received == 1)
  }
}
