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
  func `Condition expressions and else branches do not shadow prepared inputs`() {
    let source = """
      import VISOR
      @LazyViewModel(Model.self) struct Screen: View {
        var body: some View {
          if viewModel.state.isEditing {
            Child(title: viewModel.bindings.title)
          }
          if let viewModel = other {
            Child(title: viewModel.bindings.title)
          } else {
            Child(title: viewModel.bindings.title)
          }
          if let item = viewModel.next() {
            Child(title: viewModel.bindings.title, item: item)
          }
          guard viewModel.state.isReady else { return EmptyView() }
          Child(title: viewModel.bindings.title)
        }
        private func guarded(_ other: Model?) {
          guard let viewModel = other else { return }
          _ = viewModel.bindings.title
        }
      }
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == Array(repeating: "unguarded-lazy-bindings", count: 4))
    #expect(findings.allSatisfy { $0.severity == .error })
    #expect(findings.map(\.line) == [5, 10, 13, 16])
  }

  @Test
  func `An action sender can replace plain forwarding closures`() {
    let source = """
      import VISOR
      @LazyViewModel(Model.self) struct Screen {
        var body: some View {
          Child(onAction: { viewModel.handle($0) })
          Child(send: { action in send(action) })
          Child(dispatch: { (action: Model.Action) in _ = send(action) })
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
    #expect(findings.map(\.rule) == ["prefer-action-sender", "prefer-action-sender", "prefer-action-sender"])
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

  @Test
  func `Manual bindings with trailing closures, generics, and kind imports are detected`() {
    let source = """
      import struct SwiftUI.Binding
      import VISOR
      @LazyViewModel(Model.self) struct Screen: View {
        var body: some View {
          Child(title: Binding { state.title } set: { _ = send(.change($0)) })
          Child(title: Binding<String>.init(get: { state.title }) { send(.change($0)) })
        }
      }
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == ["prefer-state-binding", "prefer-state-binding"])
    #expect(findings.allSatisfy { $0.severity == .warning })
  }
}
