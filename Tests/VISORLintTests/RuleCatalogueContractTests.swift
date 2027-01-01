// Created by avdn-dev.

import Foundation
import Testing
@testable import VISORLintRules

struct RuleCatalogueContractTests {

  // MARK: Internal

  @Test
  func `README rule tables match the typed LintRule catalogue`() throws {
    let repositoryRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let readmeURL = repositoryRoot.appendingPathComponent("README.md")
    let readme = try String(contentsOf: readmeURL, encoding: .utf8)

    enum Section {
      case none
      case errors
      case warnings
      case idioms
    }

    var section = Section.none
    var documentedErrors = Set<String>()
    var documentedWarnings = Set<String>()
    var documentedIdioms = Set<String>()

    for line in readme.split(separator: "\n", omittingEmptySubsequences: false) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("The following **errors**") {
        section = .errors
        continue
      }
      if trimmed.hasPrefix("The following **warnings**") {
        section = .warnings
        continue
      }
      if trimmed.hasPrefix("The **additional warnings**") {
        section = .idioms
        continue
      }
      if trimmed.hasPrefix("## ") {
        section = .none
        continue
      }
      guard section != .none, trimmed.hasPrefix("| `") else { continue }
      let parts = trimmed.split(separator: "`", maxSplits: 2, omittingEmptySubsequences: false)
      guard parts.count >= 2 else { continue }
      let ruleID = String(parts[1])
      switch section {
      case .errors: documentedErrors.insert(ruleID)
      case .warnings: documentedWarnings.insert(ruleID)
      case .idioms: documentedIdioms.insert(ruleID)
      case .none: break
      }
    }

    let catalogueErrors = Set(LintRule.allCases.filter { $0.defaultSeverity == .error && !$0.requiresIdioms }.map(\.id))
    let catalogueWarnings = Set(LintRule.allCases.filter { $0.defaultSeverity == .warning && !$0.requiresIdioms }.map(\.id))
    let catalogueIdioms = Set(LintRule.allCases.filter { $0.defaultSeverity == .warning && $0.requiresIdioms }.map(\.id))

    #expect(documentedErrors == catalogueErrors)
    #expect(documentedWarnings == catalogueWarnings)
    #expect(documentedIdioms == catalogueIdioms)
    #expect(LintRule.allCases.allSatisfy { !($0.defaultSeverity == .error && $0.requiresIdioms) })
  }

  @Test(arguments: LintRule.allCases)
  func `Every catalogued rule enforces its ID, severity, and mode contract`(rule: LintRule) throws {
    let pair = Self.contractSample(for: rule)

    #expect(lint(pair.passing, includeIdioms: false).isEmpty)
    #expect(lint(pair.passing, includeIdioms: true).isEmpty)

    let standardFindings = lint(pair.failing, includeIdioms: false)
    let idiomFindings = lint(pair.failing, includeIdioms: true)

    if rule.requiresIdioms {
      #expect(standardFindings.filter { $0.rule == rule.id }.isEmpty)
    } else {
      let finding = try #require(standardFindings.first(where: { $0.rule == rule.id }))
      #expect(finding.severity == rule.defaultSeverity)
    }

    let idiomFinding = try #require(idiomFindings.first(where: { $0.rule == rule.id }))
    #expect(idiomFinding.severity == rule.defaultSeverity)
  }

  // MARK: Private

  private struct ContractSample {
    let failing: String
    let passing: String
  }

  private static func contractSample(for rule: LintRule) -> ContractSample {
    switch rule {
    case .recursiveStateBinding:
      ContractSample(
        failing: """
          import VISOR
          @ViewModel final class Editor {
            enum Action { @StateBinding(\\State.title) case edit(String) }
            func handle(_ action: Action) -> ActionCompletion {
              switch action {
              case .edit(let value): bindings.title.wrappedValue = value
              }
              return .completed
            }
          }
          """,
        passing: """
          import VISOR
          @ViewModel final class Editor {
            enum Action { @StateBinding(\\State.title) case edit(String) }
            @discardableResult
            func handle(_ action: Action) -> ActionCompletion {
              switch action {
              case .edit(let value): updateState(\\.title, to: value)
              }
              return .completed
            }
          }
          """,
      )

    case .effectWaitsForItself:
      ContractSample(
        failing: """
          import VISOR
          final class Editor {
            let queue = SerialEffectQueue()
            func save() { queue.enqueue { await self.queue.finish() } }
          }
          """,
        passing: """
          import VISOR
          final class Editor {
            let queue = SerialEffectQueue()
            func save() async { _ = queue.enqueue { 1 }; await queue.finish() }
          }
          """,
      )

    case .routedFactoryWithoutRouter:
      ContractSample(
        failing: """
          import VISOR
          @ViewModel final class Editor {}
          func make() {
            let factory: Editor.Factory = .routed { Editor(router: $0) }
            _ = factory.makeViewModel()
          }
          """,
        passing: """
          import VISOR
          @ViewModel final class Editor {}
          func make() {
            let factory = Editor.Factory { Editor() }
            _ = factory.makeViewModel()
          }
          """,
      )

    case .unstableObservationSource:
      ContractSample(
        failing: """
          import VISORObservation
          struct Status {
            var current: ObservationSource<Int> { .constant(0) }
          }
          """,
        passing: """
          import VISORObservation
          struct Status {
            let current: ObservationSource<Int> = .constant(0)
          }
          """,
      )

    case .unretainedEffectOwner:
      ContractSample(
        failing: """
          import VISOR
          func load() { LatestEffect().run { 42 } }
          """,
        passing: """
          import VISOR
          final class Loader {
            let effect = LatestEffect()
            func load() { effect.run { 42 } }
          }
          """,
      )

    case .strongEffectOwner:
      ContractSample(
        failing: """
          import VISOR
          final class Editor {
            let effect = LatestEffect()
            func save() { effect.run(for: self) { [self] in value } receive: { _, _ in } }
          }
          """,
        passing: """
          import VISOR
          final class Editor {
            let effect = LatestEffect()
            func save() { effect.run(for: self) { [value = self.value] in value } receive: { model, value in model.apply(value) } }
          }
          """,
      )

    case .unstableModalIdentity:
      ContractSample(
        failing: """
          import SwiftUI
          import VISOR
          enum Modal: SheetDestination {
            case settings
            var id: UUID { UUID() }
          }
          """,
        passing: """
          import SwiftUI
          import VISOR
          struct Modal: SheetDestination {
            let id = UUID()
          }
          """,
      )

    case .taskInActionHandler:
      ContractSample(
        failing: """
          import VISOR
          @ViewModel final class Player {
            func handle(_ action: Action) -> ActionCompletion {
              Task { await play() }
              return .completed
            }
          }
          """,
        passing: """
          import VISOR
          @ViewModel final class Player {
            let effect = LatestEffect()
            @discardableResult
            func handle(_ action: Action) -> ActionCompletion {
              effect.run { await play() }.completion
            }
          }
          """,
      )

    case .taskInReaction:
      ContractSample(
        failing: """
          import VISOR
          @ViewModel final class SyncModel {
            @Reaction(source: \\SyncModel.source)
            func onChange(_ value: Int) {
              Task { await sync(value) }
            }
          }
          """,
        passing: """
          import VISOR
          @ViewModel final class SyncModel {
            @Reaction(source: \\SyncModel.source)
            func onChange(_ value: Int) async {
              await sync(value)
            }
          }
          """,
      )

    case .unguardedLazyBindings:
      ContractSample(
        failing: """
          import VISOR
          @LazyViewModel(Model.self) struct Screen: View {
            var body: some View { Child(title: viewModel.bindings.title) }
          }
          """,
        passing: """
          import VISOR
          @LazyViewModel(Model.self) struct Screen: View {
            var body: some View { Child(title: bindings.title) }
          }
          """,
      )

    case .emptyPendingContent:
      ContractSample(
        failing: """
          import SwiftUI
          import VISOR
          @LazyViewModel(Model.self) struct Screen: View {
            var pendingContent: some View { EmptyView() }
            var body: some View { Text(state.title) }
          }
          """,
        passing: """
          import SwiftUI
          import VISOR
          @LazyViewModel(Model.self) struct Screen: View {
            var pendingContent: some View { ProgressView() }
            var body: some View { Text(state.title) }
          }
          """,
      )

    case .removedReadyContent:
      ContractSample(
        failing: """
          import VISOR
          @LazyViewModel(Model.self) struct Screen: View {
            func readyContent(state: Model.State) -> some View { Text(state.title) }
          }
          """,
        passing: """
          import VISOR
          @LazyViewModel(Model.self) struct Screen: View {
            var body: some View { Text(state.title) }
          }
          """,
      )

    case .earlyLazyAccess:
      ContractSample(
        failing: """
          import VISOR
          @LazyViewModel(Model.self) struct Screen: View {
            var body: some View { Text(state.title) }
          }
          extension Screen {
            var title: String { state.title }
          }
          """,
        passing: """
          import VISOR
          @LazyViewModel(Model.self) struct Screen: View {
            var body: some View { Text(title) }
          }
          private extension Screen {
            var title: String { state.title }
          }
          """,
      )

    case .invalidEffectCapacity:
      ContractSample(
        failing: """
          import VISOR
          let queue = SerialEffectQueue(capacity: 0)
          """,
        passing: """
          import VISOR
          let queue = SerialEffectQueue(capacity: 1)
          """,
      )

    case .serialEffectSelfDependency:
      ContractSample(
        failing: """
          import VISOR
          let queue = SerialEffectQueue()
          func run() {
            queue.enqueue { [queue] in _ = await queue.enqueue { 1 }.result }
          }
          """,
        passing: """
          import VISOR
          let queue = SerialEffectQueue(capacity: 1)
          func run() {
            queue.enqueue { [queue] in _ = await queue.enqueue { 1 }.result }
          }
          """,
      )

    case .invalidHistoryCapacity:
      ContractSample(
        failing: """
          import VISORTesting
          func exercise() async throws {
            try await observe(sut, maximumCommitCountPerAction: 0) { _ in }
          }
          """,
        passing: """
          import VISORTesting
          func exercise() async throws {
            try await observe(sut, maximumCommitCountPerAction: 1) { _ in }
          }
          """,
      )

    case .expectBeforePerformCompletes:
      ContractSample(
        failing: """
          import VISORTesting
          func exercise() async throws {
            try await observe(sut) { test in
              test.expect(\\.count, hasExactChanges: [])
            }
          }
          """,
        passing: """
          import VISORTesting
          func exercise() async throws {
            try await observe(sut) { test in
              await test.perform(.increment)
              test.expect(\\.count, hasExactChanges: [1])
            }
          }
          """,
      )

    case .nestedPerform:
      ContractSample(
        failing: """
          import VISORTesting
          func exercise() async throws {
            try await observe(sut) { test in
              await test.perform {
                await test.perform(.increment)
              }
            }
          }
          """,
        passing: """
          import VISORTesting
          func exercise() async throws {
            try await observe(sut) { test in
              await test.perform(.increment)
              await test.perform(.increment)
            }
          }
          """,
      )

    case .nestedObservationOfSameModel:
      ContractSample(
        failing: """
          import VISORTesting
          func exercise() async throws {
            let sut = Model()
            try await observe(sut) { _ in
              try await observe(sut) { _ in }
            }
          }
          """,
        passing: """
          import VISORTesting
          func exercise() async throws {
            let sut = Model()
            try await observe(sut) { _ in }
            try await observe(sut) { _ in }
          }
          """,
      )

    case .duplicateExactChange:
      ContractSample(
        failing: """
          import VISORTesting
          func exercise() async throws {
            try await observe(sut) { test in
              await test.perform(.increment)
              test.expect(\\.count, hasExactChanges: [1, 1])
            }
          }
          """,
        passing: """
          import VISORTesting
          func exercise() async throws {
            try await observe(sut) { test in
              await test.perform(.increment)
              test.expect(\\.count, hasExactChanges: [1, 2])
            }
          }
          """,
      )

    case .unawaitedActionHandle:
      ContractSample(
        failing: """
          import VISORTesting
          func exercise() async throws {
            try await observe(sut) { _ in
              await sut.handle(.refresh)
            }
          }
          """,
        passing: """
          import VISORTesting
          func exercise() async throws {
            try await observe(sut) { test in
              await test.perform(.refresh)
            }
          }
          """,
      )

    case .rawStateMutationInView:
      ContractSample(
        failing: """
          import SwiftUI
          import VISOR
          @LazyViewModel(Model.self) struct Screen: View {
            var body: some View {
              Button("Reset") { state[\\.title] = "" }
            }
          }
          """,
        passing: """
          import SwiftUI
          import VISOR
          @LazyViewModel(Model.self) struct Screen: View {
            var body: some View {
              Button("Reset") { send(.reset) }
            }
          }
          """,
      )

    case .unretainedRouterInView:
      ContractSample(
        failing: """
          import SwiftUI
          import VISOR
          struct RootScreen: View {
            let router = Router<AppScene>()
            var body: some View { EmptyView() }
          }
          """,
        passing: """
          import SwiftUI
          import VISOR
          struct RootScreen: View {
            @State private var router = Router<AppScene>()
            var body: some View { EmptyView() }
          }
          """,
      )

    case .invalidDeepLinkScheme:
      ContractSample(
        failing: """
          import VISOR
          func configure(_ router: Router<AppScene>) throws {
            try router.configureDeepLinks(scheme: "myapp://", parsers: [])
          }
          """,
        passing: """
          import VISOR
          func configure(_ router: Router<AppScene>) throws {
            try router.configureDeepLinks(scheme: "myapp", parsers: [])
          }
          """,
      )

    case .internalVisorBridgeUsage:
      ContractSample(
        failing: """
          import SwiftUI
          import VISOR
          struct Misuse: View {
            @Environment(\\._visorRouter) private var router
            var body: some View { EmptyView() }
          }
          """,
        passing: """
          import SwiftUI
          import VISOR
          struct Clean: View {
            @Environment(Router<AppScene>.self) private var router
            var body: some View { EmptyView() }
          }
          """,
      )

    case .misplacedLazyPresentation:
      ContractSample(
        failing: """
          import VISOR
          @LazyViewModel(Model.self) struct Screen: View {
            var body: some View { Text(state.title) }
          }
          extension Screen {
            var pendingContent: some View { ProgressView() }
          }
          """,
        passing: """
          import VISOR
          @LazyViewModel(Model.self) struct Screen: View {
            var pendingContent: some View { ProgressView() }
            var body: some View { Text(state.title) }
          }
          """,
      )

    case .manualModelObservation:
      ContractSample(
        failing: """
          import Observation
          import VISOR
          @ViewModel final class Model {
            func start() { withObservationTracking { read() } onChange: { start() } }
          }
          """,
        passing: """
          import Observation
          import VISOR
          @ViewModel final class Model {
            func start() { read() }
          }
          """,
      )

    case .preferDeclarativeObservation:
      ContractSample(
        failing: """
          import VISOR
          import VISORObservation
          @ViewModel final class Model {
            let snapshots: ObservationSource<Int>
            func listen() async throws {
              for try await value in snapshots { apply(value) }
            }
          }
          """,
        passing: """
          import VISOR
          import VISORObservation
          @ViewModel final class Model {
            let events: AsyncStream<Int>
            func listen() async {
              for await value in events { apply(value) }
            }
          }
          """,
      )

    case .preferStateBinding:
      ContractSample(
        failing: """
          import SwiftUI
          import VISOR
          @LazyViewModel(Model.self) struct Screen: View {
            var body: some View {
              Child(title: Binding(get: { state.title }, set: { send(.change($0)) }))
            }
          }
          """,
        passing: """
          import SwiftUI
          import VISOR
          @LazyViewModel(Model.self) struct Screen: View {
            var body: some View {
              Child(title: bindings.title)
            }
          }
          """,
      )

    case .unjoinedActionEffect:
      ContractSample(
        failing: """
          import VISOR
          @ViewModel final class Editor {
            let owner = LatestEffect()
            func handle(_ action: Action) -> ActionCompletion {
              owner.run { 42 }
              return .completed
            }
          }
          """,
        passing: """
          import VISOR
          @ViewModel final class Editor {
            let owner = LatestEffect()
            @discardableResult
            func handle(_ action: Action) -> ActionCompletion {
              owner.run { 42 }.completion
            }
          }
          """,
      )

    case .queuedStateReread:
      ContractSample(
        failing: """
          import VISOR
          @ViewModel final class Editor {
            let queue = SerialEffectQueue()
            func save() { queue.enqueue { await service.save(self.state.title) } }
          }
          """,
        passing: """
          import VISOR
          @ViewModel final class Editor {
            let queue = SerialEffectQueue()
            func save() { queue.enqueue { [title = self.state.title] in await service.save(title) } }
          }
          """,
      )

    case .staleEffectCommit:
      ContractSample(
        failing: """
          import VISOR
          @ViewModel final class Editor {
            let search = LatestEffect()
            func load() {
              search.runWithContext { [weak self, service] context in
                let value = await service.load()
                self?.updateState(\\.title, to: value)
              }
            }
          }
          """,
        passing: """
          import VISOR
          @ViewModel final class Editor {
            let search = LatestEffect()
            func load() {
              search.runWithContext { [weak self, service] context in
                let value = await service.load()
                try context.checkCancellation()
                self?.updateState(\\.title, to: value)
              }
            }
          }
          """,
      )

    case .unboundedSnapshotWait:
      ContractSample(
        failing: """
          import Testing
          import VISORObservation
          import VISORTesting
          struct Tests {
            let snapshots: ObservationSource<Bool> = .constant(false)
            @Test func sample() async throws { try await snapshots.waitUntil { $0 } }
          }
          """,
        passing: """
          import Testing
          import VISORObservation
          import VISORTesting
          struct Tests {
            let snapshots: ObservationSource<Bool> = .constant(false)
            @Test(.timeLimit(.minutes(1))) func sample() async throws { try await snapshots.waitUntil { $0 } }
          }
          """,
      )

    case .pollingInObservationTest:
      ContractSample(
        failing: """
          import VISORTesting
          func exercise() async throws {
            try await observe(sut) { _ in
              for _ in 0..<5 { await Task.yield() }
            }
          }
          """,
        passing: """
          import VISORTesting
          func exercise() async throws {
            try await observe(sut) { test in
              await test.perform(.refresh)
            }
          }
          """,
      )

    case .sleepInObservationTest:
      ContractSample(
        failing: """
          import VISORTesting
          func exercise() async throws {
            try await observe(sut) { _ in
              try await Task.sleep(for: .milliseconds(10))
            }
          }
          """,
        passing: """
          import VISORTesting
          func exercise() async throws {
            try await observe(sut) { test in
              await test.perform(.refresh)
            }
          }
          """,
      )

    case .invalidSuppression:
      ContractSample(
        failing: """
          import VISOR
          // visor-lint:disable:next made-up-rule
          let value = 1
          """,
        passing: """
          import VISOR
          // visor-lint:disable:next unretained-effect-owner - retained by test fixture
          func submit() { LatestEffect().run {} }
          """,
      )

    case .preferActionSender:
      ContractSample(
        failing: """
          import VISOR
          @LazyViewModel(Model.self) struct Screen: View {
            var body: some View { Child(onAction: { send($0) }) }
          }
          """,
        passing: """
          import VISOR
          @LazyViewModel(Model.self) struct Screen: View {
            var body: some View { Child(send: send) }
          }
          """,
      )

    case .preferSynthesisedInitialisation:
      ContractSample(
        failing: """
          import VISOR
          @ViewModel final class Model {
            let service: Service
            let state: State
            final class State { var count = 0 }
            init(service: Service) {
              self.service = service
              self.state = State()
            }
          }
          """,
        passing: """
          import VISOR
          @ViewModel final class Model {
            let service: Service
            final class State { var count = 0 }
          }
          """,
      )

    case .preferEffectOwner:
      ContractSample(
        failing: """
          import VISOR
          @ViewModel final class Model {
            private var work: Task<Void, Never>?
            func reload() {
              work?.cancel()
              work = Task { await fetch() }
            }
          }
          """,
        passing: """
          import VISOR
          @ViewModel final class Model {
            private let work = LatestEffect()
            func reload() { work.run { await fetch() } }
          }
          """,
      )

    case .redundantActionCompletion:
      ContractSample(
        failing: """
          import VISOR
          let none = ActionCompletion.all([])
          """,
        passing: """
          import VISOR
          let none = ActionCompletion.completed
          """,
      )

    case .preferDirectPerform:
      ContractSample(
        failing: """
          import VISORTesting
          func exercise() async throws {
            try await observe(sut) { test in
              await test.perform { await sut.handle(.refresh).wait() }
            }
          }
          """,
        passing: """
          import VISORTesting
          func exercise() async throws {
            try await observe(sut) { test in
              await test.perform(.refresh)
            }
          }
          """,
      )

    case .discardedActionCompletion:
      ContractSample(
        failing: """
          import VISORTesting
          func exercise() async throws {
            try await observe(sut) { test in
              await test.perform { sut.handle(.refresh) }
            }
          }
          """,
        passing: """
          import VISORTesting
          func exercise() async throws {
            try await observe(sut) { test in
              await test.perform(.refresh)
            }
          }
          """,
      )

    case .redundantTaskAroundActionDispatch:
      ContractSample(
        failing: """
          import VISOR
          func trigger(_ send: Model.ActionSender) {
            Task { await send(.save)?.wait() }
          }
          """,
        passing: """
          import VISOR
          func trigger(_ send: Model.ActionSender) {
            send(.save)
          }
          """,
      )

    case .nonViewRouterContentClosure:
      ContractSample(
        failing: """
          import SwiftUI
          import VISOR
          struct Shell: View {
            @State private var router = Router<AppScene>()
            var body: some View {
              RouterHost(
                router: router,
                pushContent: { route in
                  switch route {
                  case .detail: DetailView()
                  }
                },
                sheetContent: S.init,
                fullScreenContent: F.init,
              ) { HomeView() }
            }
          }
          """,
        passing: """
          import SwiftUI
          import VISOR
          struct Shell: View {
            @State private var router = Router<AppScene>()
            var body: some View {
              RouterHost(
                router: router,
                pushContent: P.init,
                sheetContent: S.init,
                fullScreenContent: F.init,
              ) { HomeView() }
            }
          }
          """,
      )

    case .directRouterInLazyView:
      ContractSample(
        failing: """
          import SwiftUI
          import VISOR
          @LazyViewModel(FeatureModel.self) struct FeatureScreen: View {
            @Environment(Router<AppScene>.self) private var router
            var body: some View { Text(state.title) }
          }
          """,
        passing: """
          import SwiftUI
          import VISOR
          @LazyViewModel(FeatureModel.self) struct FeatureScreen: View {
            var body: some View {
              Button("Next") { send(.openDetail) }
            }
          }
          """,
      )

    case .missingDiscardableResultOnHandle:
      ContractSample(
        failing: """
          import VISOR
          @ViewModel final class Editor {
            func handle(_ action: Action) -> ActionCompletion { .completed }
          }
          """,
        passing: """
          import VISOR
          @ViewModel final class Editor {
            @discardableResult
            func handle(_ action: Action) -> ActionCompletion { .completed }
          }
          """,
      )
    }
  }
}
