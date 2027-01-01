// Created by avdn-dev.

import Testing
@testable import VISORLintRules

struct DownstreamGuardrailsTests {
  @Test
  func `Unawaited action handles are caught on observed, lazy, and declared view models`() {
    let source = """
      import VISOR
      import VISORTesting
      @ViewModel final class Player {
        @discardableResult
        func handle(_ action: Action) -> ActionCompletion { .completed }
        func trigger() async throws {
          await handle(.refresh)
          await self.handle(.refresh)
          await self.handle(.refresh).wait()
          try await observe(self) { _ in
            await self.handle(.refresh)
          }
        }
      }
      @LazyViewModel(Player.self) struct PlayerScreen: View {
        var body: some View {
          Button("Go") {}
            .task {
              await viewModel.handle(.refresh)
              await viewModel.handle(.refresh).wait()
              try? await observe(viewModel) { _ in
                await viewModel.handle(.refresh)
              }
            }
        }
      }
      func exercise(_ player: Player, _ helper: Player.Helper, _ service: OtherService) async throws {
        await player.handle(.refresh)
        await helper.handle(.refresh)
        await service.handle(.refresh)
        try await observe(context.sut) { test in
          await test.perform {
            await context.sut.handle(.refresh)
            await context.sut.handle(.refresh).wait()
          }
        }
        try await observe(player) { _ in
          await player.handle(.refresh)
        }
        try await observe(player.child) { _ in
          await player.child.handle(.refresh)
        }
        try await observe(context.sut) { context in
          await context.sut.handle(.refresh)
        }
        try await observe(context.sut) { _ in
          if let context = optionalContext {
            await context.sut.handle(.refresh)
          }
        }
      }
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == Array(repeating: "unawaited-action-handle", count: 9))
    #expect(findings.allSatisfy { $0.severity == .error })
    #expect(findings.map(\.line) == [7, 8, 11, 19, 22, 28, 33, 38, 41])

    let testingOnly = """
      import VISORTesting
      @ViewModel final class LocalModel {}
      func check(_ sut: LocalModel) async throws {
        try await observe(sut) { _ in
          await sut.handle(.refresh)
        }
      }
      """
    #expect(lint(testingOnly).map(\.rule) == ["unawaited-action-handle"])
  }

  @Test
  func `Raw state mutations in SwiftUI views are caught while ViewModel and read-only uses stay valid`() {
    let source = #"""
    import SwiftUI
    import VISOR
    @LazyViewModel(Model.self) struct EditorScreen: View {
      var body: some View {
        TextField("Draft", text: $state[\.draft])
        TextField("Note", text: Bindable(state)[\.note])
        Button("Clear") { state[\.errorAlert] = nil }
        Button("Toggle") { viewModel.state[\.isFlagged].toggle() }
        Button("Chain") {
          state[\.draft].title = "x"
          state[\.items][0] = item
        }
        Text(state[\.title])
        Text(state[\.draft].title)
        TextField("Name", text: bindings.name)
      }
    }
    struct ContentView: View {
      let state: Model.State
      var body: some View {
        Button("Reset") { state[\.count] += 1 }
      }
    }
    @ViewModel final class Model {
      func mutate() {
        state[\.count] = 1
      }
    }
    """#
    let findings = lint(source)
    #expect(findings.map(\.rule) == Array(repeating: "raw-state-mutation-in-view", count: 7))
    #expect(findings.allSatisfy { $0.severity == .error })
    #expect(findings.map(\.line) == [5, 6, 7, 8, 10, 11, 21])
  }

  @Test
  func `Reaction methods must not spawn unstructured tasks`() {
    let source = """
      import VISOR
      @ViewModel final class SyncModel {
        @Reaction(source: \\SyncModel.source)
        func onChange(_ value: Int) {
          Task { await sync(value) }
          Task.detached { await sync(value) }
          record { Task { await sync(value) } }
        }
        @VISOR.Reaction(source: \\SyncModel.source, selecting: \\Snapshot.count)
        func onCount(_ value: Int) async {
          await sync(value)
        }
      }
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == ["task-in-reaction", "task-in-reaction"])
    #expect(findings.allSatisfy { $0.severity == .error })
    #expect(findings.map(\.line) == [5, 6])
  }

  @Test
  func `Views must retain Router in State rather than constructing it inline`() {
    let source = """
      import SwiftUI
      import VISOR
      struct BadRoot: View {
        let router = Router<AppScene>()
        let inferred: Router<AppScene> = .init()
        var body: some View {
          VStack {
            RouterHost(router: Router<AppScene>(), pushContent: P.init, sheetContent: S.init, fullScreenContent: F.init) {
              EmptyView()
            }
          }
        }
      }
      struct GoodRoot: View {
        @State private var router = Router<AppScene>()
        let injected: Router<AppScene>
        var body: some View {
          Button("Reset") { router = Router<AppScene>() }
          Text(Router<AppScene>.helperTitle())
        }
      }
      struct PreviewWrapper: View {
        let router = Router<AppScene>.preview(root: .home)
        var body: some View { EmptyView() }
      }
      struct MyApp: App {
        let router = Router<AppScene>()
        var body: some Scene { WindowGroup { EmptyView() } }
      }
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == Array(repeating: "unretained-router-in-view", count: 3))
    #expect(findings.allSatisfy { $0.severity == .error })
    #expect(findings.map(\.line) == [4, 5, 8])
  }

  @Test
  func `Static invalid deep link schemes fail while valid RFC 3986 schemes and throws expectations pass`() {
    let source = """
      import Testing
      import VISOR
      func configure(_ router: Router<AppScene>) throws {
        try router.configureDeepLinks(scheme: "", parsers: [])
        try router.configureDeepLinks(scheme: "myapp://", parsers: [])
        try router.configureDeepLinks(scheme: "123app", parsers: [])
        try router.configureDeepLinks(scheme: "my_app", parsers: [])
        try router.configureDeepLinks(scheme: "myapp+beta-1.0", parsers: [])
        #expect(throws: DeepLinkConfigurationError.invalidScheme) {
          try router.configureDeepLinks(scheme: "bad://", parsers: [])
        }
        #require(throws: DeepLinkConfigurationError.invalidScheme) {
          try router.configureDeepLinks(scheme: "worse://", parsers: [])
        }
      }
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == Array(repeating: "invalid-deep-link-scheme", count: 4))
    #expect(findings.allSatisfy { $0.severity == .error })
    #expect(findings.map(\.line) == [4, 5, 6, 7])
  }

  @Test
  func `Internal VISOR macro bridge symbols are rejected outside testable imports`() {
    let consumer = """
      import SwiftUI
      import VISOR
      import struct VISORTestDoubles._TestDoubleStorage
      struct Misuse: View {
        @Environment(\\._visorRouter) private var router
        @_LazyViewModelState private var presentation: _LazyViewModelPresentation<Model>
        var body: some View { EmptyView() }
        func forward<Value>(_ selection: KeyPath<Model.State._VISORSelectors, _StateField<Model.State, Value>>) {
          _ = selection
          _ = _StateField("count", keyPath: \\Model.State.count)
          _ = _TestDoubleStorage(0)
        }
      }
      """
    let findings = lint(consumer)
    #expect(findings.map(\.rule) == Array(repeating: "internal-visor-bridge-usage", count: 5))
    #expect(findings.allSatisfy { $0.severity == .error })
    #expect(findings.map(\.line) == [5, 6, 6, 10, 11])

    let testableConsumer = consumer.replacingOccurrences(of: "import VISOR", with: "@testable import VISOR")
    #expect(lint(testableConsumer).isEmpty)
  }

  @Test
  func `Sleep and while yield polling inside observe scopes are reported while injected sleep closures pass`() {
    let source = """
      import VISORTesting
      func exercise() async throws {
        try await Task.sleep(for: .milliseconds(10))
        try await observe(sut) { test in
          try await Task.sleep(for: .milliseconds(10))
          while !done { await Task.yield() }
          let helper = FakeClock(sleep: { try await Task.sleep(for: $0) })
          await test.perform {
            try await Task.sleep(nanoseconds: 1_000)
          }
          try await observe(other) { _ in
            try await Task.sleep(for: .milliseconds(5))
          }
        }
      }
      """
    let findings = lint(source)
    #expect(
      findings.map(\.rule) == [
        "sleep-in-observation-test",
        "polling-in-observation-test",
        "sleep-in-observation-test",
        "sleep-in-observation-test",
      ]
    )
    #expect(findings.allSatisfy { $0.severity == .warning })
    #expect(findings.map(\.line) == [5, 6, 9, 12])
  }

  @Test
  func `Redundant Task wrappers around synchronous action dispatch warn only with idioms`() {
    let source = """
      import VISOR
      @ViewModel final class Editor {
        func trigger() {
          Task { await handle(.save).wait() }
        }
      }
      func handleButtons(_ viewModel: Model, _ urlHandler: URLHandler, send: Model.ActionSender) {
        Task { await viewModel.handle(.save).wait() }
        Task { await send(.save)?.wait() }
        _ = Task { _ = await viewModel.handle(.refresh).wait() }
        Task { await urlHandler.handle(url) }
        let kept = Task { await viewModel.handle(.save).wait() }
        Task.detached { await viewModel.handle(.save).wait() }
        Task {
          await viewModel.handle(.save).wait()
          notify()
        }
      }
      func startSave(_ viewModel: Model) -> Task<Void, Never> {
        Task { await viewModel.handle(.save).wait() }
      }
      var computedSave: Task<Void, Never> {
        Task { await viewModel.handle(.save).wait() }
      }
      """
    #expect(lint(source).isEmpty)
    let findings = lint(source, includeIdioms: true)
    #expect(findings.map(\.rule) == Array(repeating: "redundant-task-around-action-dispatch", count: 4))
    #expect(findings.allSatisfy { $0.severity == .warning })
    #expect(findings.map(\.line) == [4, 8, 9, 10])
  }

  @Test
  func `Router content closures with branching or helper methods suggest dedicated View initialisers`() {
    let source = """
      import SwiftUI
      import VISOR
      struct Shell<PushView: View>: View {
        @State private var router = Router<AppScene>()
        let forwardedPush: (AppScene.Push) -> PushView
        var body: some View {
          RouterHost(
            router: router,
            pushContent: pushContent,
            sheetContent: { sheet in
              switch sheet {
              case .settings: SettingsView()
              }
            },
            fullScreenContent: FullScreenContent.init
          ) { HomeView() }
          RouterStack(
            router: router,
            pushContent: forwardedPush,
            sheetContent: { _ in EmptyView() },
            fullScreenContent: { _ in EmptyView() }
          ) { HomeView() }
          RouterStack(router: router) { route in
            switch route {
            case .detail: DetailView()
            }
          } content: { HomeView() }
        }
      }
      """
    #expect(lint(source).isEmpty)
    let findings = lint(source, includeIdioms: true)
    #expect(findings.map(\.rule) == Array(repeating: "non-view-router-content-closure", count: 3))
    #expect(findings.allSatisfy { $0.severity == .warning })
    #expect(findings.map(\.line) == [9, 10, 23])
  }

  @Test
  func `Direct router access in lazy views warns unless the view mounts a RouterHost or RouterStack`() {
    let source = """
      import SwiftUI
      import VISOR
      @LazyViewModel(FeatureModel.self) struct FeatureScreen: View {
        @Environment(Router<AppScene>.self) private var router
        var body: some View {
          NavigationButton(push: .detail) { Text(state.title) }
        }
      }
      @LazyViewModel(ShellModel.self) struct ShellScreen: View {
        @Environment(Router<AppScene>.self) private var router
        var body: some View {
          RouterHost(router: router, pushContent: P.init, sheetContent: S.init, fullScreenContent: F.init) {
            Text(state.title)
          }
        }
      }
      """
    #expect(lint(source).isEmpty)
    let findings = lint(source, includeIdioms: true)
    #expect(findings.map(\.rule) == ["direct-router-in-lazy-view", "direct-router-in-lazy-view"])
    #expect(findings.allSatisfy { $0.severity == .warning })
    #expect(findings.map(\.line) == [4, 6])
  }

  @Test
  func `ViewModel handle returning ActionCompletion suggests discardableResult with idioms`() {
    let source = """
      import VISOR
      @ViewModel final class First {
        func handle(_ action: Action) -> ActionCompletion { .completed }
      }
      @ViewModel final class Second {}
      extension Second {
        func handle(_ action: Self.Action) -> VISOR.ActionCompletion { .completed }
      }
      @ViewModel final class Clean {
        @discardableResult
        func handle(_ action: Action) -> ActionCompletion { .completed }
      }
      """
    #expect(lint(source).isEmpty)
    let findings = lint(source, includeIdioms: true)
    #expect(findings.map(\.rule) == ["missing-discardable-result-on-handle", "missing-discardable-result-on-handle"])
    #expect(findings.allSatisfy { $0.severity == .warning })
    #expect(findings.map(\.line) == [3, 7])
  }
}
