// Created by avdn-dev.

import Foundation
import Testing
@testable import VISORLintRules

struct PendingContentTests {
  @Test(arguments: [false, true])
  func `A flat component must mount a stored pending view in both modes`(idioms: Bool) throws {
    let source = """
      import SwiftUI
      import VISOR
      @LazyViewModel(Model.self) struct Row: View {
        private static let pendingContent = EmptyView()
        private let failureContent = EmptyView()
        var body: some View { Text(state.name) }
      }
      """
    let findings = lint(source, includeIdioms: idioms)
    #expect(findings.map(\.rule) == ["empty-pending-content"])
    let finding = try #require(findings.first)
    #expect(finding.line == 4)
    #expect(finding.severity == .error)
    let mounted = source.replacingOccurrences(of: "pendingContent = EmptyView()", with: "pendingContent = ProgressView()")
    #expect(lint(mounted, includeIdioms: idioms).isEmpty)
  }

  @Test(arguments: [false, true])
  func `Empty pendingContent is an error in both lint modes`(idioms: Bool) throws {
    let source = """
      import SwiftUI
      import VISOR
      @VISOR.LazyViewModel(Model.self) struct Screen: View {
        var pendingContent: some View {
          SwiftUI.EmptyView()
        }
        var body: some View { EmptyView() }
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
    "var pendingContent: some View { EmptyView().ignoresSafeArea() }",
    "var pendingContent: some View { EmptyView().accessibilityHidden(true) }",
    "var pendingContent: some View { EmptyView().id(\"empty\") }",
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
  func `Ordinary content calls do not define the pending view`(expression: String) {
    let source = """
      import VISOR
      @LazyViewModel(Model.self) struct Screen {
        var body: some View { \(expression) }
      }
      """
    #expect(lint(source, includeIdioms: true).isEmpty)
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
        var body: some View { EmptyView() }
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

  @Test
  func `Kind-imported SwiftUI.EmptyView still triggers empty pending content`() {
    let source = """
      import struct SwiftUI.EmptyView
      import VISOR
      @LazyViewModel(Model.self) struct Screen: View {
        var pendingContent: some View { EmptyView() }
        var body: some View { Text(state.title) }
      }
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == ["empty-pending-content"])
    #expect(findings.first?.severity == .error)
  }
}
