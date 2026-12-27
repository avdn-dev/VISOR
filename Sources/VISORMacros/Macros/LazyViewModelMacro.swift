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
    guard let view = declaration.as(StructDeclSyntax.self) else {
      context.diagnose(Diagnostic(node: node, message: VISORDiagnostic.notAStruct(macroName: "LazyViewModel")))
      return []
    }
    guard
      case .argumentList(let arguments) = node.arguments,
      let first = arguments.first,
      let type = first.expression.as(MemberAccessExprSyntax.self),
      type.declName.baseName.text == "self",
      let base = type.base
    else {
      diagnose("@LazyViewModel requires (ViewModel.self)", at: node, in: context)
      return []
    }
    let model = base.trimmedDescription
    let policy = arguments.first { $0.label?.text == "observationPolicy" }?.expression.trimmedDescription
      ?? ".alwaysObserving"
    guard arguments.dropFirst().allSatisfy({ $0.label?.text == "observationPolicy" }) else {
      diagnose("@LazyViewModel uses pendingContent and failureContent properties for custom presentation", at: node, in: context)
      return []
    }
    if
      let old = view.memberBlock.members.compactMap({ $0.decl.as(FunctionDeclSyntax.self) })
        .first(where: { $0.name.text == "readyContent" })
    {
      diagnose(
        "Move readyContent into var body: some View. Use state, bindings, send and viewModel directly. Put persistent UI in a parent view or toolbar(_:).",
        at: old.name,
        in: context,
      )
      return []
    }
    return FlatComponentMacro.members(view, model: model, policy: policy, context: context)
  }

  // MARK: Private

  private static func diagnose(
    _ message: String,
    at node: some SyntaxProtocol,
    in context: some MacroExpansionContext,
  ) {
    context.diagnose(Diagnostic(node: node, message: LazyViewDiagnostic(message: message)))
  }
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
