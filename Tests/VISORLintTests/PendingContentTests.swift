// Created by avdn-dev.

import Testing
@testable import VISORLintRules

struct PendingContentTests {
  @Test(arguments: [false, true])
  func `Empty pendingContent is an error in both lint modes`(idioms: Bool) throws {
    let source = """
      import SwiftUI
      import VISOR
      @VISOR.LazyViewModel(Model.self) struct Screen: View {
        var pendingContent: some View {
          SwiftUI.EmptyView()
        }
        func readyContent(state: Model.State) -> some View { EmptyView() }
      }
      """
    let findings = lint(source, includeIdioms: idioms)
    #expect(findings.count == 1)
    let finding = try #require(findings.first)
    #expect(finding.rule == "empty-pending-content")
    #expect(finding.severity == .error)
    #expect(finding.line == 5)
    #expect(finding.column == 5)
    #expect(finding.message.contains("Color.clear"))
  }

  @Test(arguments: [
    "let pendingContent = EmptyView()",
    "var pendingContent: some View { get { return EmptyView.init() } }",
    "@ViewBuilder var pendingContent: some View { }",
    "var pendingContent: some View { Group { EmptyView() } }",
    "var pendingContent: some View { Group { EmptyView(); AnyView(EmptyView()) } }",
    "var pendingContent: some View { Group(content: { EmptyView() }) }",
    "var pendingContent: some View { SwiftUI.AnyView(EmptyView()) }",
    "var pendingContent: some View { EmptyView().frame(height: 0) }",
    "var pendingContent: some View { EmptyView().background(Color.blue) }",
    "var pendingContent: some View { ForEach(0..<0) { _ in ProgressView() } }",
    "var pendingContent: some View { ForEach(3..<3, id: \\.self) { _ in ProgressView() } }",
    "@ViewBuilder var pendingContent: some View { if loading { ProgressView() } }",
    "@ViewBuilder var pendingContent: some View { if loading { ProgressView() } else { EmptyView() } }",
    "var pendingContent: some View { Group { switch mode { case .idle: EmptyView() default: ProgressView() } } }",
  ])
  func `A pending placeholder needs a child on every visible path`(property: String) {
    let source = """
      import VISOR
      @LazyViewModel(Model.self) struct Screen {
        \(property)
      }
      """
    #expect(lint(source).map(\.rule) == ["empty-pending-content"])
  }

  @Test
  func `The diagnostic points to EmptyView after a local declaration`() throws {
    let source = """
      import VISOR
      @LazyViewModel(Model.self) struct Screen {
        var pendingContent: some View {
          let _ = record()
          return EmptyView()
        }
      }
      """
    let finding = try #require(lint(source).first)
    #expect(finding.line == 5)
    #expect(finding.column == 12)
  }

  @Test(arguments: [
    "content { _ in Text(\"Ready\") } pending: { EmptyView() }",
    "self.content(ready: { _ in Text(\"Ready\") }, pending: { Group { } })",
    "VStack { content { _ in EmptyView() } pending: { if loading { ProgressView() } } }.padding()",
  ])
  func `Inline content checks the pending builder`(expression: String) {
    let source = """
      import VISOR
      @LazyViewModel(Model.self) struct Screen {
        var body: some View { \(expression) }
      }
      """
    #expect(lint(source).map(\.rule) == ["empty-pending-content"])
  }

  @Test(arguments: [
    "Color.clear",
    "ProgressView()",
    "Text(\"\")",
    "Color.clear.frame(width: 0, height: 0)",
    "VStack { EmptyView() }",
    "Group { EmptyView(); ProgressView() }",
    "Group { if loading { EmptyView() }; Color.clear }",
    "Group { if loading { ProgressView() }; if !loading { Color.clear } }",
    "Group { if loading { ProgressView() } else { Color.clear } }",
    "Group { if true { ProgressView() } }",
    "Group { if false { EmptyView() } else { ProgressView() } }",
    "Group(subviews: EmptyView()) { _ in Color.clear }",
    "CustomPlaceholder()",
    "Other.EmptyView()",
    "ForEach(items) { item in Text(item.title) }",
    "ForEach(0..<1) { _ in ProgressView() }",
  ])
  func `Concrete siblings and unknown view implementations stay valid`(expression: String) {
    let source = """
      import SwiftUI
      import VISOR
      @LazyViewModel(Model.self) struct Screen {
        var pendingContent: some View { \(expression) }
      }
      """
    #expect(lint(source, includeIdioms: true).isEmpty)
  }

  @Test
  func `Empty ready and failure views and unrelated declarations stay valid`() {
    let source = """
      import VISOR
      struct Other { var pendingContent: some View { EmptyView() } }
      @Other.LazyViewModel(Model.self) struct Unrelated { let pendingContent = EmptyView() }
      @LazyViewModel(Model.self) struct Default {
        var failureContent: some View { EmptyView() }
        func readyContent(state: Model.State) -> some View { EmptyView() }
      }
      @LazyViewModel(Model.self) struct Inline {
        var body: some View {
          content { _ in EmptyView() } pending: { ProgressView() } failure: { EmptyView() }
          other.content { _ in EmptyView() } pending: { EmptyView() }
          Other { content in content(ready: {}, pending: { EmptyView() }) }
        }
      }
      """
    #expect(lint(source, includeIdioms: true).isEmpty)
  }

  @Test
  func `A local EmptyView type does not hide a qualified SwiftUI.EmptyView`() {
    let source = """
      import SwiftUI
      import VISOR
      struct EmptyView {}
      @LazyViewModel(Model.self) struct Local { let pendingContent = EmptyView() }
      @LazyViewModel(Model.self) struct Explicit { let pendingContent = SwiftUI.EmptyView() }
      """
    #expect(lint(source).map(\.line) == [5])
  }
}
