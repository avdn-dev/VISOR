// Created by avdn-dev.

import Testing
@testable import VISORLintRules

struct GuidanceTests {
  @Test
  func `Action handlers submit asynchronous work to a retained owner`() {
    let source = """
      import VISOR
      @MainActor @Observable @VISOR.ViewModel final class Player {
        func handle(_ action: Self.Action) -> VISOR.ActionCompletion {
          switch action {
          case .play:
            let work = Task<Void, Never>(priority: .background) { await play() }
          case .pause:
            _Concurrency.Task.detached(operation: pause)
            Task.immediate { await pause() }
            Task.immediateDetached { await pause() }
          }
          return .completed
        }
      }
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == Array(repeating: "task-in-action-handler", count: 4))
    #expect(findings.map(\.line) == [6, 8, 9, 10])
  }

  @Test
  func `Task helpers and nested work have independent scopes`() {
    let source = """
      import VISOR
      @ViewModel final class Player {
        func handle(_ action: Action) -> ActionCompletion {
          // Task.detached { await play() }
          print("Task { }")
          Task.checkCancellation()
          record { Task { await play() } }
          func later() { Task(operation: play) }
          struct Adapter { func play() { Task(operation: play) } }
          return requests.run { await play() }.completion
        }
        func handle(_ other: Other) -> ActionCompletion { Task(operation: play); return .completed }
      }
      """
    #expect(lint(source).isEmpty)
  }

  @Test
  func `Only direct model methods track source state`() {
    let source = """
      import Observation
      import VISOR
      @ViewModel final class Player {
        init() {
          Observation.withObservationTracking({ read() }, onChange: refresh)
        }
        func refresh() {
          withObservationTracking { read() } onChange: { refresh() }
          adapter.withObservationTracking { read() } onChange: { refresh() }
        }
        class Adapter {
          func read() { withObservationTracking { read() } onChange: {} }
        }
      }
      """
    #expect(lint(source).map(\.rule) == ["manual-model-observation", "manual-model-observation"])
  }

  @Test
  func `Lazy views use session bindings inside rendering closures`() {
    let source = """
      import VISOR
      @VISOR.LazyViewModel(Player.self) struct Screen {
        var body: some View {
          content.toolbar { Item(bindings: VISOR.ViewModelBindings<Player>.init(player)) }
        }
        func readyContent(viewModel: Player) -> some View {
          Form { Item(bindings: ViewModelBindings(viewModel)) }
        }
        func prepare() { _ = ViewModelBindings(player) }
      }
      """
    #expect(lint(source).map(\.rule) == ["unguarded-lazy-bindings", "unguarded-lazy-bindings"])
  }

  @Test
  func `Unrelated symbols and shadowed API names keep their own meaning`() {
    let source = """
      import VISOR
      import enum Local.Task
      struct ViewModelBindings { init(_ viewModel: Player) {} }
      func withObservationTracking(_ read: () -> Void, onChange: () -> Void) {}
      @ViewModel final class Player {
        func handle(_ action: Action) -> ActionCompletion {
          Other.Task.detached(operation: work)
          Task { work() }
          withObservationTracking { read() } onChange: { refresh() }
          return .completed
        }
      }
      @LazyViewModel(Player.self) struct Screen {
        func readyContent(viewModel: Player) -> some View { ViewModelBindings(viewModel) }
      }
      """
    #expect(lint(source).isEmpty)
    #expect(lint("""
      import AnotherFramework
      @ViewModel final class Player {
        func handle(_ action: Action) -> ActionCompletion {
          Task(operation: fetch)
          return .completed
        }
      }
      """).isEmpty)
  }
}
