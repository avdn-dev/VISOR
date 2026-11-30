// Created by avdn-dev.

import SwiftSyntax

extension UsageVisitor {
  func checkBindingRedispatch(_ assignment: SequenceExprSyntax) {
    guard
      types.modules.contains("VISOR"),
      let lhs = assignment.elements.first,
      assignment.elements.dropFirst().first?.is(AssignmentExprSyntax.self) == true,
      let path = memberPath(lhs),
      path.suffix(3).first == "bindings", path.last == "wrappedValue",
      path.count == 3 || (path.count == 4 && path.first == "self"),
      let branch = assignment.nearest(SwitchCaseSyntax.self),
      case .case(let label) = branch.label, label.caseItems.count == 1,
      let pattern = label.caseItems.first?.pattern,
      let parentSwitch = branch.nearest(SwitchExprSyntax.self),
      let handler = parentSwitch.nearest(FunctionDeclSyntax.self),
      handler.name.text == "handle", handler.signature.parameterClause.parameters.count == 1,
      !handler.modifiers.contains(where: { ["static", "class"].contains($0.name.text) }),
      let parameter = handler.signature.parameterClause.parameters.first,
      parameter.firstName.text == "_", parameter.type.words == ["Action"],
      parentSwitch.subject.words == [(parameter.secondName ?? parameter.firstName).text],
      let model = handler.nearest(ClassDeclSyntax.self), types.models.contains(model.name.text),
      let actions = model.memberBlock.members.compactMap({ $0.decl.as(EnumDeclSyntax.self) })
        .first(where: { $0.name.text == "Action" })
    else { return }
    var ancestor = assignment.parent
    while let node = ancestor, node.id != handler.id {
      if node.is(ClosureExprSyntax.self) || node.is(FunctionDeclSyntax.self) { return }
      ancestor = node.parent
    }
    let words = Array(pattern.words.drop(while: { $0 == "let" || $0 == "var" }))
    guard words.first == ".", words.count >= 2 else { return }
    let caseName = words[1]
    let field = path[path.count - 2]
    if path.first == "bindings" {
      // A local binding or pattern can hide the generated property.
      let names = LocalBindingNames(viewMode: .sourceAccurate)
      names.walk(handler)
      if names.shadowsBindings { return }
    }
    let bound = actions.memberBlock.members.compactMap { $0.decl.as(EnumCaseDeclSyntax.self) }.contains { declaration in
      guard declaration.elements.count == 1, declaration.elements.first?.name.text == caseName else { return false }
      return declaration.attributes.contains {
        guard
          let attribute = $0.as(AttributeSyntax.self),
          types.matches(attribute.attributeName.words, module: "VISOR", name: "StateBinding"),
          case .argumentList(let arguments) = attribute.arguments
        else { return false }
        return arguments.first?.expression.words == ["\\", "State", ".", field]
      }
    }
    if bound {
      report(
        Syntax(lhs),
        "recursive-state-binding",
        "Use updateState to commit this field. Writing its binding dispatches the same action again.",
      )
    }
  }
}

// MARK: - LocalBindingNames

private final class LocalBindingNames: SyntaxVisitor {
  var shadowsBindings = false

  override func visit(_ node: IdentifierPatternSyntax) -> SyntaxVisitorContinueKind {
    if node.identifier.text == "bindings" { shadowsBindings = true }
    return .skipChildren
  }
}
