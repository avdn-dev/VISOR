// Created by avdn-dev.

import Foundation
import Testing
@testable import VISORLintRules

private let viewConformances = ["", ": View", ": SwiftUI.View", ": @MainActor View", ": @MainActor SwiftUI.View"]

// MARK: - LazyExtensionChecksTests

struct LazyExtensionChecksTests {
  @Test(arguments: viewConformances, [
    "init() { self.init(label: \"New\"); log(state.title) }",
    "init() { self.init(label: \"New\"); log(summary) }",
    "var summaryText: String { self.state.title }",
    "func save() { send(.save) }",
    "var preparedModel: Model { viewModel }",
    "var titleField: some View { TextField(\"Title\", text: bindings.title) }",
    "var previewContent: some View { body }",
  ])
  func `A same-file extension diagnoses prepared inputs at the point of use`(conformance: String, member: String) {
    let source = """
      import VISOR
      @VISOR.LazyViewModel(Model.self)
      struct Editor\(conformance) {
        let label: String
        var body: some View { Text(summary) }
        private var summary: String { state.title }
      }
      extension Editor {
        \(member)
      }
      """
    for idioms in [false, true] {
      let findings = lint(source, includeIdioms: idioms)
      #expect(findings.map(\.rule) == ["early-lazy-access"])
      #expect(findings.first?.severity == .error)
      #expect(findings.first?.line == 9)
    }
  }

  @Test(arguments: viewConformances)
  func `Private helpers can connect initialisers and toolbar controls to preparation across extensions`(conformance: String) {
    let source = """
      import VISOR
      private extension Editor {
        func recordTitle() { log(summary) }
      }
      @LazyViewModel(Model.self)
      struct Editor\(conformance) {
        let label: String
        init(label: String) { self.label = label; recordTitle() }
        var body: some View { Text(summary) }
        private var summary: String { title }
        private func toolbar(_ status: Status) -> some ToolbarContent { ToolbarItem { Text(summary) } }
      }
      private extension Editor {
        var title: String { state.title }
      }
      """
    for idioms in [false, true] {
      let findings = lint(source, includeIdioms: idioms)
      #expect(findings.map(\.rule) == ["early-lazy-access", "early-lazy-access"])
      #expect(findings.map(\.line) == [8, 11])
      #expect(findings.allSatisfy { $0.severity == .error })
    }
  }

  @Test(arguments: viewConformances)
  func `Private prepared helpers and ordinary inputs remain available in extensions`(conformance: String) {
    let source = """
      import VISOR
      @LazyViewModel(Model.self)
      struct Editor\(conformance) {
        let label: String
        var body: some View { Button(summary, action: save) }
        private func toolbar(_ status: Status) -> some ToolbarContent {
          ToolbarItem { Button(status.state?.title ?? label) { status.send(.save) } }
        }
      }
      private extension Editor {
        var summary: String { label + state.title }
        func save() { send(.save) }
      }
      extension Editor {
        init(state: Draft) { self.init(label: state.title) }
        init(draft: Draft) { self.init(label: draft.state.title) }
        func titles(_ drafts: [Draft]) -> [String] { drafts.map { state in state.title } }
        func format(_ item: Draft) -> String { let state = item.state; return state.title }
        var caption: String { label }
        func format(viewModel: Draft) -> String { viewModel.title }
      }
      extension Article {
        var summary: String { state.title }
      }
      """
    #expect(lint(source).isEmpty)
    #expect(lint(source, includeIdioms: true).isEmpty)
  }

  @Test(arguments: viewConformances, [
    "var pendingContent: some View { ProgressView() }",
    "var failureContent: some View { Text(label) }",
    "private static let pendingContent = ProgressView()",
    "private static let failureContent = Text(\"Unavailable\")",
    "private static let pendingContent: some View = ProgressView().padding()",
    "private var pendingContent: SwiftUI.Text { Text(label) }",
    "private var failureContent: Text { Text(label) }",
    "private func toolbar(_ status: Status) -> some ToolbarContent { ToolbarItem { Text(label) } }",
  ])
  func `Presentation declarations belong in the main type`(conformance: String, declaration: String) {
    let source = """
      import VISOR
      @LazyViewModel(Model.self)
      struct Editor\(conformance) {
        let label: String
        var body: some View { Text(label) }
        INSERT_MEMBER
      }
      extension Editor {
        INSERT_EXTENSION
        func toolbar(_ label: String) -> String { label }
      }
      """
    for idioms in [false, true] {
      let misplaced = source.replacingOccurrences(of: "INSERT_MEMBER", with: "")
        .replacingOccurrences(of: "INSERT_EXTENSION", with: declaration)
      let findings = lint(misplaced, includeIdioms: idioms)
      #expect(findings.map(\.rule) == ["misplaced-lazy-presentation"])
      #expect(findings.first?.severity == .warning)
      #expect(findings.first?.line == 9)
      let correct = source.replacingOccurrences(of: "INSERT_MEMBER", with: declaration)
        .replacingOccurrences(of: "INSERT_EXTENSION", with: "")
      #expect(lint(correct, includeIdioms: idioms).isEmpty)
    }
  }

  @Test(arguments: ["LazyViewModelStatus<Model>", "VISOR.LazyViewModelStatus<Feature.Model>"])
  func `A toolbar in an extension needs the generated Status hook in the component`(status: String) {
    let source = """
      import VISOR
      @LazyViewModel(Model.self)
      struct Editor: View {
        var body: some View { Text(state.title) }
      }
      private extension Editor {
        func toolbar(_ status: \(status)) -> some ToolbarContent {
          ToolbarItem { Text(status.state?.title ?? "Preparing") }
        }
      }
      """
    for idioms in [false, true] {
      let findings = lint(source, includeIdioms: idioms)
      #expect(findings.map(\.rule) == ["misplaced-lazy-presentation"])
      #expect(findings.first?.severity == .warning)
      #expect(findings.first?.line == 7)
      #expect(findings.first?.message.contains("private func toolbar(_ status: Status)") == true)
    }
  }

  @Test
  func `Unrelated extension members and shadowed toolbar types remain available`() {
    let source = """
      import VISOR
      struct LazyViewModelStatus<Model> {}
      @LazyViewModel(Model.self)
      struct Editor: View {
        var body: some View { Text(state.title) }
      }
      private extension Editor {
        static let pendingContentLabel = Text("Preparing")
        var failureContentTitle: String { "Unavailable" }
        func toolbar(_ status: LazyViewModelStatus<Model>) {}
        func toolbar(_ status: Other.LazyViewModelStatus<Model>) {}
        func toolbar(_ status: VISOR.LazyViewModelStatus<Model>?) {}
        func toolbar(_ status: VISOR.LazyViewModelStatus<Model>, label: String) {}
        func controls(_ status: VISOR.LazyViewModelStatus<Model>) {}
      }
      extension Article {
        static let failureContent = Text("Unavailable")
        func toolbar(_ status: VISOR.LazyViewModelStatus<Model>) {}
      }
      """
    for idioms in [false, true] {
      #expect(lint(source, includeIdioms: idioms).isEmpty)
    }
  }

  @Test(arguments: viewConformances, ["", "public ", "private "])
  func `A flat body keeps extension checks at every access level`(conformance: String, access: String) {
    let source = """
      import VISOR
      @LazyViewModel(Model.self)
      public struct Header\(conformance) {
        \(access)var body: some View { Text("Header") }
      }
      struct Legacy: View {
        var body: some View { content }
        func readyContent(state: Model.State) -> some View { Text(state.title) }
      }
      extension Legacy {
        var summary: String? { state?.title }
      }
      """
    let extensionEdits = """

      extension Header {
        var pendingContent: some View { ProgressView() }
        var summary: String { state.title }
      }
      """
    for idioms in [false, true] {
      #expect(lint(source, includeIdioms: idioms).isEmpty)
      let findings = lint(source + extensionEdits, includeIdioms: idioms)
      #expect(findings.map(\.rule) == ["misplaced-lazy-presentation", "early-lazy-access"])
      #expect(findings.map(\.severity) == [.warning, .error])
    }
  }
}
