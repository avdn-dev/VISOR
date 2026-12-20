// Created by avdn-dev.

import Testing
@testable import VISORLintRules

struct LazyViewChecksTests {
  @Test
  func `A placeholder cannot mount the generated lazy content`() {
    let source = """
      import VISOR
      @LazyViewModel(Model.self) struct Unmounted {
        var body: some View { EmptyView() }
      }
      @LazyViewModel(Model.self) struct Mounted {
        var body: some View { content.navigationTitle("Example") }
      }
      @LazyViewModel(Model.self) struct Delegated {
        var body: some View { screen }
        var screen: some View { content }
      }
      struct Other { var body: some View { EmptyView() } }
      """
    #expect(lint(source).map(\.rule) == ["unmounted-lazy-content"])
  }

  @Test
  func `Ready state cannot gate the only mount of lazy content`() {
    let source = """
      import VISOR
      @LazyViewModel(Model.self) struct Conditional {
        var body: some View { if let state { content } else { ProgressView() } }
      }
      @LazyViewModel(Model.self) struct ConditionalTitle {
        var body: some View { if let ready = state { content.navigationTitle(ready.title) } }
      }
      @VISOR.LazyViewModel(Model.self) struct Missing {
        var body: some View { if state != nil { content } }
      }
      @LazyViewModel(Model.self) struct AlwaysMounted {
        var body: some View { if let state { content } else { content } }
      }
      @LazyViewModel(Model.self) struct Unrelated {
        var body: some View { if let state = another { content } }
      }
      @LazyViewModel(Model.self) struct Data {
        var body: some View { if let content = state { content } }
      }
      """
    #expect(lint(source).map(\.rule) == Array(repeating: "readiness-deadlock", count: 3))
  }

  @Test
  func `Only optional unused inputs can be removed without breaking the macro contract`() {
    let source = """
      import VISOR
      @LazyViewModel(Model.self) struct Screen {
        func readyContent(state: Model.State, viewModel model: Model, bindings: Model.Bindings) -> some View {
          Child(viewModel: model)
        }
      }
      @LazyViewModel(Model.self) struct Minimal {
        func readyContent(state: Model.State) -> some View { EmptyView() }
      }
      @LazyViewModel(Model.self) struct Both {
        func readyContent(state: Model.State, viewModel: Model) -> some View { EmptyView() }
      }
      @LazyViewModel(Model.self) struct Captured {
        func readyContent(state: Model.State, viewModel: Model) -> some View {
          Button(state.title) { [viewModel] in viewModel.reset() }
        }
      }
      """
    #expect(lint(source).isEmpty)
    let findings = lint(source, includeIdioms: true)
    #expect(findings.map(\.rule) == Array(repeating: "unused-ready-content-parameter", count: 3))
    #expect(findings.allSatisfy { $0.severity == .warning })
    #expect(findings.map(\.line) == [3, 3, 11])
  }

  @Test
  func `Local functions and shorthand references can consume a ready input`() {
    let source = """
      import VISOR
      @LazyViewModel(Model.self) struct Captured {
        func readyContent(state: Model.State, viewModel: Model) -> some View {
          func title() -> String { state.title }
          return Child(title: title(), viewModel: viewModel)
        }
      }
      @LazyViewModel(Model.self) struct Nested {
        func readyContent(viewModel: Model) -> some View {
          func child(viewModel: Other) -> some View { Child(other: viewModel.bindings) }
          return child(viewModel: viewModel.other)
        }
      }
      @LazyViewModel(Model.self) struct Shorthand {
        func readyContent(state: Model.State, viewModel: Model) -> some View {
          if let state { Child(state: state, viewModel: viewModel) }
        }
      }
      @LazyViewModel(Model.self) struct Projected {
        func readyContent(@Bindable state: Model.State, viewModel: Model) -> some View {
          Child(title: $state.title, viewModel: viewModel)
        }
      }
      """
    #expect(lint(source, includeIdioms: true).isEmpty)
  }

  @Test
  func `Ready bindings guard writes on the current model only`() {
    let source = """
      import VISOR
      @VISOR.LazyViewModel(Model.self) struct Screen {
        func readyContent(viewModel model: Model, bindings: Model.Bindings) -> some View {
          Child(title: model.bindings.title, body: bindings.body, other: other.bindings)
        }
      }
      @LazyViewModel(Model.self) struct Shadow {
        func readyContent(viewModel: Model) -> some View {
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
        func readyContent(viewModel model: Model) -> some View {
          Child(onAction: { model.handle($0) })
          Child(send: { action in send(action) })
          Child(send: send)
          Child(onAction: { await model.handle($0).wait() })
          Child(onAction: { model.handle(.changed($0)) })
          Child(onDisappear: { model.handle($0) })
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
        func readyContent(state: Model.State, viewModel: Model) -> some View {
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
