// Created by avdn-dev.

import Testing
@testable import VISORLintRules

struct LazyViewChecksTests {
  @Test(arguments: [false, true])
  func `The removed method reports a migration error only on lazy components`(idioms: Bool) {
    let source = """
      import VISOR
      @LazyViewModel(Model.self) struct Screen: View {
        func readyContent(state: Model.State) -> some View { Text(state.title) }
      }
      @LazyViewModel(Model.self) struct Prepared: View {
        var body: some View { Text(state.title) }
      }
      struct Other { func readyContent() -> some View { Text("Example") } }
      """
    let findings = lint(source, includeIdioms: idioms)
    #expect(findings.map(\.rule) == ["removed-ready-content"])
    #expect(findings.map(\.severity) == [.error])
    #expect(findings.map(\.line) == [3])
  }

  @Test(arguments: [false, true])
  func `Prepared helpers check the hosted model and respect local bindings`(idioms: Bool) {
    let source = """
      import VISOR
      @LazyViewModel(Model.self) struct Screen: View {
        var body: some View { Child(title: bindings.title) }
        private var detail: some View { Child(title: self.viewModel.bindings.title) }
        private func row(viewModel: Other) -> some View { Child(title: viewModel.bindings.title) }
      }
      extension Screen {
        private var title: some View { Child(title: ViewModelBindings(viewModel).title) }
      }
      """
    let findings = lint(source, includeIdioms: idioms)
    #expect(findings.map(\.rule) == ["unguarded-lazy-bindings", "unguarded-lazy-bindings"])
    #expect(findings.map(\.severity) == [.error, .error])
    #expect(findings.map(\.line) == [4, 8])
  }

  @Test
  func `Ready bindings guard writes on the current model only`() {
    let source = """
      import VISOR
      @VISOR.LazyViewModel(Model.self) struct Screen {
        var body: some View {
          Child(title: viewModel.bindings.title, body: bindings.body, other: other.bindings)
        }
      }
      @LazyViewModel(Model.self) struct Shadow {
        var body: some View {
          ForEach(items) { viewModel in Child(other: viewModel.bindings) }
        }
      }
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == ["unguarded-lazy-bindings"])
    #expect(findings.first?.severity == .error)
  }

  @Test
  func `An action sender can replace plain forwarding closures`() {
    let source = """
      import VISOR
      @LazyViewModel(Model.self) struct Screen {
        var body: some View {
          Child(onAction: { viewModel.handle($0) })
          Child(send: { action in send(action) })
          Child(send: send)
          Child(onAction: { await viewModel.handle($0).wait() })
          Child(onAction: { viewModel.handle(.changed($0)) })
          Child(onDisappear: { viewModel.handle($0) })
          Other(onAction: { another.handle($0) })
        }
      }
      """
    #expect(lint(source).isEmpty)
    let findings = lint(source, includeIdioms: true)
    #expect(findings.map(\.rule) == ["prefer-action-sender", "prefer-action-sender"])
    #expect(findings.allSatisfy { $0.severity == .warning })
  }

  @Test
  func `A manual binding can forward an unchanged value to a single action`() {
    let source = """
      import SwiftUI
      import VISOR
      @LazyViewModel(Model.self) struct Screen {
        var body: some View {
          Child(title: Binding(get: { state.title }, set: { send(.change($0)) }))
          Child(title: SwiftUI.Binding(get: { viewModel.state.title }, set: { x in viewModel.handle(.change(x)) }))
          Child(title: Binding(get: { state.title }, set: { send(.change($0.uppercased())) }))
          Child(title: Binding(get: { local.title }, set: { send(.change($0)) }))
          Child(title: Other.Binding(get: { state.title }, set: { send(.change($0)) }))
        }
      }
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == ["prefer-state-binding", "prefer-state-binding"])
    #expect(findings.allSatisfy { $0.severity == .warning })
  }
}
