import Foundation
import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacros
import Testing
import VISORMacros

struct FlatDiagnosticTests {

  // MARK: Internal

  @Test
  func `Static and instance placeholders run inside the corresponding lazy builders`() throws {
    let source = """
      struct Editor: View {
        private static let pendingContent = ProgressView()
        private var failureContent: Text { Text(caption) }
        var body: some View { Text(state.title) }
      }
      """
    let result = try expand(source)
    #expect(result.diagnostics.isEmpty)
    #expect(result.members.contains("Self.pendingContent"))
    #expect(result.members.contains("failure: { failureContent }"))
  }

  @Test(arguments: ["pendingContent", "failureContent"], ["", "static "])
  func `Placeholder methods receive a diagnostic on their name`(name: String, modifier: String) throws {
    let result = try expand("""
      struct Editor: View {
        var body: some View { Text(state.title) }
        private \(modifier)func \(name)() -> some View { Text("Draft") }
      }
      """)
    #expect(result.diagnostics.count == 1)
    let diagnostic = try #require(result.diagnostics.first)
    #expect(diagnostic.diagMessage.severity == .error)
    #expect(diagnostic.node.trimmedDescription == name)
    #expect(diagnostic.message.contains("Declare \(name) as a view property"))
    #expect(result.members.contains("_visorMount()"))
  }

  @Test(arguments: ["pendingContent", "failureContent"])
  func `An unprepared view cannot read the prepared viewModel`(property: String) throws {
    let source = """
      struct Editor: View {
        var body: some View { Text(viewModel.state.title) }
        var \(property): some View { Text(viewModel.state.title) }
      }
      """
    let result = try expand(source)
    #expect(result.diagnostics.count == 1)
    #expect(result.diagnostics.first?.message.contains(property) == true)
  }

  @Test(arguments: ["", "internal ", "public ", "package ", "fileprivate "])
  func `A visible body uses one guarded expression and keeps the host as Body`(access: String) throws {
    let source = """
      public struct Editor: View {
        \(access)var body: some View { Text(state.title) }
      }
      """
    let result = try expand(source)
    #expect(result.diagnostics.isEmpty)
    #expect(result.members.contains("public typealias Body = VISOR._FlatHost<Self>"))
    #expect(!result.members.contains("_visorPreparedBody"))
    #expect(!result.members.contains("Text(state.title)"))
    #expect(result.members.contains("return _VisorPrepared(component: prepared)"))
    #expect(result.members.contains("component.body"))
    let attributes = try bodyAttributes(source)
    #expect(attributes.contains("@SwiftUI.ViewBuilder"))
    #expect(attributes.contains { $0.hasPrefix("@VISOR._PreparedViewBody(") })
  }

  @Test(arguments: ["var body: Text { Text(summary) }", "var body: some View { get { Text(summary) } }"])
  func `An unsupported visible getter receives one actionable diagnostic`(getter: String) throws {
    let source = "struct Editor: View { \(getter) }"
    let result = try expand(source)
    #expect(result.diagnostics.count == 1)
    #expect(result.diagnostics.first?.message.contains("without an explicit get block") == true)
    #expect(try bodyAttributes(source) == ["@SwiftUI.ViewBuilder"])
  }

  @Test
  func `An unfinished call is diagnosed only by the original parser`() throws {
    let source = """
      struct Editor: View {
        var body: some View { Button("Save" action: save) }
      }
      """
    #expect(try bodyAttributes(source) == ["@SwiftUI.ViewBuilder"])
  }

  @Test
  func `A private body needs no generated copy`() throws {
    let source = """
      struct Editor: View {
        private var body: some View { Text(state.title) }
      }
      """
    let result = try expand(source)
    #expect(result.diagnostics.isEmpty)
    #expect(result.members.contains("component.body"))
    #expect(!result.members.contains("_visorPreparedBody"))
    let attributes = try bodyAttributes(source)
    #expect(attributes == ["@SwiftUI.ViewBuilder"])
  }

  @Test
  func `An existing ViewBuilder is applied only once`() throws {
    let source = """
      struct Editor: View {
        @ViewBuilder var body: some View { Text(state.title) }
      }
      """
    let attributes = try bodyAttributes(source)
    #expect(attributes.count == 1)
    #expect(attributes.first?.hasPrefix("@VISOR._PreparedViewBody(") == true)
  }

  @Test(arguments: [": View", ": SwiftUI.View", ": View, Identifiable", ""])
  func `The macro adds View only when the component omits it`(inheritance: String) throws {
    let source = """
      struct Editor\(inheritance) {
        let id: Int
        var body: some View { Text(state.title) }
      }
      """
    let result = try expand(source)
    #expect(result.diagnostics.isEmpty)
    #expect(result.members.contains("typealias Body = VISOR._FlatHost<Self>"))
    let extensions = try conformances(source)
    #expect(extensions.count == 1)
    let generated = try #require(extensions.first)
    #expect(generated.contains("VISOR._FlatComponent"))
    #expect(generated.contains("SwiftUI.View") == inheritance.isEmpty)
  }

  @Test(arguments: ["@MainActor", "@preconcurrency"], ["View", "SwiftUI.View"])
  func `An attributed View conformance keeps its isolation and namespace`(attribute: String, type: String) throws {
    let source = """
      struct Editor: \(attribute) \(type) {
        var body: some View { Text(state.title) }
      }
      """
    let result = try expand(source)
    #expect(result.diagnostics.isEmpty)
    #expect(result.members.contains("private struct _VisorPrepared: \(type)"))
    let isolation = attribute == "@MainActor" ? "@MainActor " : ""
    #expect(try conformances(source) == ["extension Editor: \(isolation)VISOR._FlatComponent {}"])
  }

  @Test(arguments: [
    "private func toolbar(status: Status)",
    "func toolbar(_ status: Status)",
    "private static func toolbar(_ status: Status)",
    "private mutating func toolbar(_ status: Status)",
    "private func toolbar(_ status: Status) async",
    "private func toolbar(_ status: Status) throws",
  ])
  func `An invalid toolbar keeps Status and the body guard without mounting controls`(_ signature: String) throws {
    let source = """
      struct Editor: View {
        var body: some View { Text(state.title) }
        \(signature) -> some ToolbarContent { ToolbarItem { Text("Draft") } }
      }
      """
    let result = try expand(source)
    #expect(result.diagnostics.count == 1)
    #expect(result.diagnostics.first?.message.contains("private func toolbar(_ status: Status)") == true)
    #expect(result.members.contains("typealias Status = VISOR.LazyViewModelStatus<Model>"))
    #expect(result.members.contains("private var _visorInputs"))
    #expect(!result.members.contains("self.toolbar("))
    #expect(!result.members.contains("_visorScenePhase"))
    #expect(try bodyAttributes(source).contains { $0.hasPrefix("@VISOR._PreparedViewBody(") })
    #expect(try conformances(source).count == 1)
  }

  @Test
  func `A reserved input leaves no references to missing generated members`() throws {
    let source = """
      struct Editor: View {
        var body: some View { Text(state) }
        let state: String
      }
      """
    let result = try expand(source)
    #expect(result.diagnostics.count == 1)
    #expect(result.diagnostics.first?.node.trimmedDescription == "state")
    #expect(result.members.isEmpty)
    #expect(try bodyAttributes(source).isEmpty)
    #expect(try conformances(source).isEmpty)
  }

  @Test
  func `The removed readyContent form reports one migration diagnostic`() throws {
    let source = """
      struct Editor: View {
        var body: some View { content }
        func readyContent(state: Model.State) -> some View { Text(state.title) }
      }
      """
    let result = try expand(source)
    #expect(result.diagnostics.count == 1)
    #expect(result.diagnostics.first?.message.contains("Move readyContent into var body") == true)
    #expect(result.members.isEmpty)
    let attributes = try bodyAttributes(source)
    #expect(attributes.isEmpty)
    let extensions = try conformances(source)
    #expect(extensions.isEmpty)
  }

  @Test(arguments: [
    ("init() { log(state.title) }", "Initialisation runs before preparation"),
    ("init() { log(summary) }", "Initialisation runs before preparation"),
    ("init() { updateLabel() }", "Initialisation runs before preparation"),
    ("var pendingContent: some View { Text(summary) }", "pendingContent"),
    ("var failureContent: some View { Button(\"Retry\") { send(.retry) } }", "failureContent"),
    ("private func toolbar(_ status: Status) -> some ToolbarContent { ToolbarItem { Text(summary) } }", "status.state"),
    (
      "private func toolbar(_ status: Status) -> some ToolbarContent { ToolbarItem { Button(\"Save\") { send(.save) } } }",
      "status.send",
    ),
    ("func save() { send(.save) }", "Keep this helper private"),
    ("var edit: Binding<String> { bindings.title }", "Keep this helper private"),
    ("var caption: String { summary }", "Keep this helper private"),
  ])
  func `Early use receives an actionable compiler error`(member: String, expected: String) throws {
    let result = try expand("""
      struct Editor: View {
        var body: some View { Text(summary) }
        private var summary: String { state.title }
        private func updateLabel() { log(summary) }
        \(member)
      }
      """)
    #expect(result.diagnostics.count == 1)
    let diagnostic = try #require(result.diagnostics.first)
    #expect(diagnostic.diagMessage.severity == .error)
    #expect(diagnostic.message.contains(expected))
    #expect(!diagnostic.node.trimmedDescription.isEmpty)
  }

  @Test(arguments: [
    ("struct Editor: View { let title: String }", "var body"),
    ("struct Editor { let title: String }", "var body"),
  ])
  func `The diagnostic explains how to declare a flat component`(source: String, expected: String) throws {
    let result = try expand(source)
    #expect(result.diagnostics.count == 1)
    #expect(result.diagnostics.first?.message.contains(expected) == true)
    #expect(result.members.isEmpty)
    #expect(try conformances(source).isEmpty)
  }

  @Test
  func `The fix-it keeps the normal body and makes only the helper private`() throws {
    let source = """
      struct Editor: View {
        var body: some View { Text(summary) }
        var summary: String { state.title }
      }
      """
    let result = try expand(source)
    #expect(result.diagnostics.count == 1)
    var corrected = Array(source.utf8)
    for diagnostic in result.diagnostics.reversed() {
      let fix = try #require(diagnostic.fixIts.first)
      #expect(fix.message.message == "Make the prepared member private")
      #expect(fix.edits.count == 1)
      let edit = try #require(fix.edits.first)
      let range = edit.range.lowerBound.utf8Offset..<edit.range.upperBound.utf8Offset
      corrected.replaceSubrange(range, with: edit.replacement.utf8)
    }
    let revised = String(decoding: corrected, as: UTF8.self)
    #expect(revised == source.replacingOccurrences(of: "var summary", with: "private var summary"))
    let secondPass = try expand(revised)
    #expect(secondPass.diagnostics.isEmpty)
  }

  @Test
  func `The macro accepts plain inputs and a persistent toolbar using status`() throws {
    let result = try expand("""
      struct Editor: View {
        let title: String
        @State private var note = ""
        init(state: Draft) {
          title = state.title
        }
        var body: some View { Text(summary) }
        private var summary: String { title + state.title }
        private func save() { send(.save) }
        var pendingContent: some View { Text(title) }
        private func toolbar(_ status: Status) -> some ToolbarContent {
          ToolbarItem {
            Button("Save") { status.send(.save) }
              .disabled(status.state?.canSave != true)
          }
        }
        func label(for item: Item) -> String { item.state.title }
        func formatted(_ item: Item) -> String { let state = item.state; return state.title }
        func titles(_ drafts: [Draft]) -> [String] { drafts.map { state in state.title } }
      }
      """)
    #expect(result.diagnostics.isEmpty)
    #expect(result.members.contains("VISOR._visorLazyViewModelContent"))
    #expect(result.members.contains("typealias Body = VISOR._FlatHost<Self>"))
    #expect(result.members.contains("self.toolbar(Status("))
    #expect(!result.members.contains("func readyContent"))
    #expect(!result.members.contains("init("))
  }

  @Test(arguments: ["title", "Self.prefix", "self.heading", "format()", "caption"])
  func `The prepared body always runs in a separate view with its original component`(expression: String) throws {
    let result = try expand("""
      struct Editor: View {
        let title: String
        var body: some View { Text(\(expression)) }
      }
      """)
    #expect(result.diagnostics.isEmpty)
    #expect(result.members.contains("private struct _VisorPrepared: View"))
    #expect(result.members.contains("let component: Editor"))
    #expect(result.members.contains("component.body"))
    #expect(result.members.contains("return _VisorPrepared(component: prepared)"))
    #expect(!result.members.contains("let title: String"))
  }

  @Test(arguments: ["", ": SwiftUI.View"])
  func `Qualified and inferred components keep the SwiftUI namespace`(_ conformance: String) throws {
    let result = try expand("""
      struct Editor\(conformance) {
        var body: some View { Text(state.title) }
      }
      """)
    #expect(result.diagnostics.isEmpty)
    #expect(result.members.contains("private struct _VisorPrepared: SwiftUI.View"))
  }

  // MARK: Private

  private func bodyAttributes(_ source: String) throws -> [String] {
    let view = try #require(DeclSyntax(stringLiteral: source).as(StructDeclSyntax.self))
    let member = try #require(view.memberBlock.members.first?.decl)
    let attributes = try LazyViewModelMacro.expansion(
      of: AttributeSyntax(stringLiteral: "@LazyViewModel(Model.self)"),
      attachedTo: view,
      providingAttributesFor: member,
      in: BasicMacroExpansionContext(),
    )
    return attributes.map(\.trimmedDescription)
  }

  private func conformances(_ source: String) throws -> [String] {
    let view = try #require(DeclSyntax(stringLiteral: source).as(StructDeclSyntax.self))
    let context = BasicMacroExpansionContext()
    let extensions = try LazyViewModelMacro.expansion(
      of: AttributeSyntax(stringLiteral: "@LazyViewModel(Model.self)"),
      attachedTo: view,
      providingExtensionsOf: TypeSyntax(stringLiteral: "Editor"),
      conformingTo: [],
      in: context,
    )
    #expect(context.diagnostics.isEmpty)
    return extensions.map(\.trimmedDescription)
  }

  private func expand(_ source: String) throws -> (members: String, diagnostics: [Diagnostic]) {
    let view = try #require(DeclSyntax(stringLiteral: source).as(StructDeclSyntax.self))
    let context = BasicMacroExpansionContext()
    let members = try LazyViewModelMacro.expansion(
      of: AttributeSyntax(stringLiteral: "@LazyViewModel(Model.self)"),
      providingMembersOf: view,
      conformingTo: [],
      in: context,
    )
    return (members.map(\.description).joined(), context.diagnostics)
  }
}
