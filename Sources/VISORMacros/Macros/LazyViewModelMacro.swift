import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxMacros

// MARK: - LazyViewModelMacro

public struct LazyViewModelMacro: MemberMacro {

  // MARK: Public

  public static func expansion(
    of node: AttributeSyntax,
    providingMembersOf declaration: some DeclGroupSyntax,
    conformingTo _: [TypeSyntax],
    in context: some MacroExpansionContext,
  ) throws -> [DeclSyntax] {
    guard let component = FlatComponentDeclaration(node, declaration, in: context) else { return [] }
    return component.members(in: context)
  }
}

// MARK: - FlatComponentDeclaration

/// All three macro roles must agree on whether the component can supply its generated members.
/// Only the member role reports errors so the compiler shows each mistake once.
struct FlatComponentDeclaration {

  // MARK: Lifecycle

  init?(
    _ node: AttributeSyntax,
    _ declaration: some DeclGroupSyntax,
    in context: (any MacroExpansionContext)? = nil,
  ) {
    func diagnose(_ message: String, at node: some SyntaxProtocol) {
      context?.diagnose(Diagnostic(node: node, message: LazyViewDiagnostic(message: message)))
    }

    guard let view = declaration.as(StructDeclSyntax.self) else {
      context?.diagnose(Diagnostic(node: node, message: VISORDiagnostic.notAStruct(macroName: "LazyViewModel")))
      return nil
    }
    guard
      case .argumentList(let arguments) = node.arguments,
      let first = arguments.first,
      let type = first.expression.as(MemberAccessExprSyntax.self),
      type.declName.baseName.text == "self",
      let base = type.base
    else {
      diagnose("@LazyViewModel requires (ViewModel.self)", at: node)
      return nil
    }
    let model = base.trimmedDescription
    let policy = arguments.first { $0.label?.text == "observationPolicy" }?.expression.trimmedDescription
      ?? ".alwaysObserving"
    guard arguments.dropFirst().allSatisfy({ $0.label?.text == "observationPolicy" }) else {
      diagnose("@LazyViewModel uses pendingContent and failureContent properties for custom presentation", at: node)
      return nil
    }
    if
      let old = view.memberBlock.members.compactMap({ $0.decl.as(FunctionDeclSyntax.self) })
        .first(where: { $0.name.text == "readyContent" })
    {
      diagnose(
        "Move readyContent into var body: some View. Use state, bindings, send and viewModel directly. Put persistent UI in a parent view or toolbar(_:).",
        at: old.name,
      )
      return nil
    }
    guard
      let body = view.memberBlock.members.compactMap({ $0.decl.as(VariableDeclSyntax.self) })
        .first(where: { $0.bindings.first?.pattern.trimmedDescription == "body" }),
      let binding = body.bindings.first,
      binding.accessorBlock != nil,
      binding.typeAnnotation != nil
    else {
      diagnose("Declare var body: some View for the prepared UI.", at: view.name)
      return nil
    }
    if
      let reserved = view.firstMemberName(in: [
        "Body",
        "Status",
        "state",
        "viewModel",
        "send",
        "bindings",
        "_VisorPrepared",
        "_visorMount",
        "_visorInputs",
        "_visorPresentation",
        "_visorScenePhase",
      ])
    {
      diagnose("@LazyViewModel reserves `\(reserved.text)` for the prepared component.", at: reserved)
      return nil
    }
    self.view = view
    self.body = body
    self.model = model
    self.policy = policy
  }

  // MARK: Internal

  let view: StructDeclSyntax
  let body: VariableDeclSyntax
  let model: String
  let policy: String

}

// MARK: - LazyViewDiagnostic

private struct LazyViewDiagnostic: DiagnosticMessage {
  let message: String

  var diagnosticID: MessageID {
    MessageID(domain: "VISOR", id: "lazyViewPresentation")
  }

  var severity: DiagnosticSeverity {
    .error
  }
}
