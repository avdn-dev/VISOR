import SwiftSyntax
import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacros
import Testing
import VISORMacros

@Suite("Lazy view presentation macro")
struct LazyViewModelMacroTests {

  // MARK: Internal

  @Test(arguments: ["", "public ", "package ", "private ", "fileprivate "])
  func `The mounted body has the access required by its view`(access: String) throws {
    let source = """
      \(access)struct Screen: View {
        var body: some View { Text(state.title) }
      }
      """
    let (members, diagnostics) = try expand(source, policy: ".pauseWhenInactive")
    #expect(diagnostics.isEmpty)
    #expect(members.contains("typealias Body = VISOR._FlatHost<Self>"))
    #expect(members.contains("observationPolicy: .pauseWhenInactive"))
    #expect(members.contains("private var state: Model.State"))
    #expect(!members.contains("Model.State?"))
    #expect(members.contains("private var bindings: VISOR.ViewModelBindings<Model>"))
    #expect(members.contains("private var send: VISOR.ViewModelActionSender<Model>"))
    #expect(members.contains("private var viewModel: Model"))
    #expect(!members.contains("var content:"))
    #expect(!members.contains("_visorScenePhase"))
    let prefix = ["public ", "package "].contains(access) ? access : ""
    #expect(members.contains("\(prefix)func _visorMount()"))
    #expect(members.contains("\(prefix)typealias Body ="))
  }

  @Test(arguments: ["Body", "Status", "bindings", "state", "send", "viewModel", "_visorPresentation", "_visorScenePhase"])
  func `Generated names have a diagnostic`(_ name: String) throws {
    let (members, diagnostics) = try expand("""
      struct Screen: View {
        var \(name) = 1
        var body: some View { Text("Ready") }
      }
      """)
    #expect(members.isEmpty)
    #expect(diagnostics.count == 1)
    #expect(diagnostics.first?.contains("reserves") == true)
  }

  @Test
  func `A component can use content as a regular input`() throws {
    let (members, diagnostics) = try expand("""
      struct Screen: View {
        let content: Text
        var body: some View { content }
      }
      """)
    #expect(diagnostics.isEmpty)
    #expect(members.contains("pending: { SwiftUI.Color.clear }"))
    #expect(members.contains("SwiftUI.ContentUnavailableView"))
  }

  @Test
  func `A method without a body gets migration guidance`() throws {
    let (members, diagnostics) = try expand("""
      struct Screen: View {
        func readyContent(state: Model.State) -> some View { Text(state.title) }
      }
      """)
    #expect(members.isEmpty)
    #expect(diagnostics.count == 1)
    #expect(diagnostics.first?.contains("Move readyContent into var body") == true)
  }

  // MARK: Private

  private func expand(_ source: String, policy: String = ".alwaysObserving") throws -> (String, [String]) {
    let view = try #require(DeclSyntax(stringLiteral: source).as(StructDeclSyntax.self))
    let context = BasicMacroExpansionContext()
    let members = try LazyViewModelMacro.expansion(
      of: AttributeSyntax(stringLiteral: "@LazyViewModel(Model.self, observationPolicy: \(policy))"),
      providingMembersOf: view,
      conformingTo: [],
      in: context,
    )
    return (members.map(\.description).joined(separator: "\n"), context.diagnostics.map(\.message))
  }
}
