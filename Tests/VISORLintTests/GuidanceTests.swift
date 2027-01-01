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
    #expect(findings.allSatisfy { $0.severity == .error })
    #expect(findings.map(\.line) == [6, 8, 9, 10])
  }

  @Test
  func `Model guidance checks also run in same-file extensions and nested tracking closures`() {
    let source = """
      import Observation
      import VISOR
      @ViewModel final class Player {}
      extension Player {
        func handle(_ action: Action) -> ActionCompletion {
          Task { await play() }
          return .completed
        }
        func watch() {
          Task { withObservationTracking { read() } onChange: { watch() } }
        }
      }
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == ["task-in-action-handler", "manual-model-observation"])
    #expect(findings.map(\.severity) == [.error, .warning])
    #expect(findings.map(\.line) == [6, 10])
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
    let findings = lint(source)
    #expect(findings.map(\.rule) == ["manual-model-observation", "manual-model-observation"])
    #expect(findings.allSatisfy { $0.severity == .warning })
  }

  @Test
  func `Lazy views only need session bindings for the hosted model`() {
    let source = """
      import VISOR
      @VISOR.LazyViewModel(Player.self) struct Screen {
        let other: Player
        var body: some View {
          Item(bindings: VISOR.ViewModelBindings<Player>.init(other))
        }
        private var child: some View {
          Form {
            Item(bindings: ViewModelBindings(viewModel))
            Item(bindings: VISOR.ViewModelBindings<Player>.init(viewModel))
            Item(bindings: viewModel.bindings)
            Item(bindings: other.bindings)
            Item(bindings: ViewModelBindings(other))
            Item(bindings: Another.ViewModelBindings(viewModel))
            Item(bindings: ViewModelBindings(self.other))
            Item(bindings: ViewModelBindings(viewModel.child))
          }
        }
        func prepare() { _ = ViewModelBindings(other) }
      }
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == Array(repeating: "unguarded-lazy-bindings", count: 3))
    #expect(findings.map(\.line) == [9, 10, 11])
    #expect(findings.allSatisfy { $0.severity == .error })
  }

  @Test
  func `Shadowing the model in one closure leaves other uses visible`() {
    let source = """
      import VISOR
      @LazyViewModel(Player.self) struct Screen {
        var body: some View {
          ForEach(players) { viewModel in
            Item(bindings: viewModel.bindings)
            Item(bindings: ViewModelBindings(viewModel))
          }
          Form { [viewModel = other] in Item(bindings: viewModel.bindings) }
          Item(bindings: ViewModelBindings(viewModel))
          Item(bindings: viewModel.bindings)
        }
      }
      """
    let findings = lint(source, includeIdioms: true)
    #expect(findings.map(\.rule) == ["unguarded-lazy-bindings", "unguarded-lazy-bindings"])
    #expect(findings.map(\.line) == [9, 10])
  }

  @Test
  func `Enabling idioms keeps the original findings and their severity`() {
    let source = """
      import VISOR
      import struct _Concurrency.Task
      import func Observation.withObservationTracking
      @ViewModel final class Player {
        @discardableResult
        func handle(_ action: Action) -> ActionCompletion {
          Task { await play() }
          withObservationTracking { read() } onChange: { refresh() }
          return ActionCompletion.all([])
        }
      }
      """
    let standard = lint(source)
    let extended = lint(source, includeIdioms: true)
    #expect(standard.map(\.rule) == ["task-in-action-handler", "manual-model-observation"])
    #expect(standard.map(\.severity) == [.error, .warning])
    #expect(extended.map(\.rule) == standard.map(\.rule) + ["redundant-action-completion"])
    #expect(extended.map(\.severity) == [.error, .warning, .warning])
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
        var body: some View { ViewModelBindings(viewModel) }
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
