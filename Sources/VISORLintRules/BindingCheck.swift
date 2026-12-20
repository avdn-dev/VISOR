// Created by avdn-dev.

import SwiftSyntax

extension UsageVisitor {

  // MARK: Internal

  func checkBindingRedispatch(_ assignment: SequenceExprSyntax) {
    guard
      types.modules.contains("VISOR"),
      let lhs = assignment.elements.first,
      assignment.elements.dropFirst().first?.is(AssignmentExprSyntax.self) == true,
      let path = memberPath(lhs),
      path.suffix(3).first == "bindings", path.last == "wrappedValue",
      path.count == 3 || (path.count == 4 && path.first == "self"),
      let handler = assignment.nearest(FunctionDeclSyntax.self),
      handler.name.text == "handle", handler.signature.parameterClause.parameters.count == 1,
      handler.parent?.is(MemberBlockItemSyntax.self) == true,
      !handler.modifiers.contains(where: { ["static", "class"].contains($0.name.text) }),
      let parameter = handler.signature.parameterClause.parameters.first,
      parameter.firstName.text == "_",
      let model = handler.nearest(ClassDeclSyntax.self), types.models.contains(model.name.text),
      ["Action", "Self.Action", "\(model.name.text).Action"].contains(parameter.type.trimmedDescription),
      let body = handler.body,
      let pattern = matchingPattern(for: (parameter.secondName ?? parameter.firstName).text, at: assignment, in: body),
      let actions = model.memberBlock.members.compactMap({ $0.decl.as(EnumDeclSyntax.self) })
        .first(where: { $0.name.text == "Action" })
    else { return }
    let words = Array(pattern.words.drop(while: { $0 == "let" || $0 == "var" }))
    guard words.first == ".", words.count >= 2 else { return }
    let caseName = words[1]
    let field = path[path.count - 2]
    // A local binding or pattern can hide either the action or the generated property.
    let names = LocalBindingNames(viewMode: .sourceAccurate)
    names.walk(body)
    if names.declared.contains((parameter.secondName ?? parameter.firstName).text) { return }
    if path.first == "bindings", names.declared.contains("bindings") { return }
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

  // MARK: Private

  private func matchingPattern(
    for action: String,
    at assignment: SequenceExprSyntax,
    in body: CodeBlockSyntax,
  ) -> PatternSyntax? {
    var child = Syntax(assignment)
    while let parent = child.parent, parent.id != body.id {
      if parent.is(ClosureExprSyntax.self) || parent.is(FunctionDeclSyntax.self) { return nil }
      if
        let branch = parent.as(SwitchCaseSyntax.self),
        branch.nearest(SwitchExprSyntax.self)?.subject.words == [action],
        case .case(let label) = branch.label, label.caseItems.count == 1
      {
        return label.caseItems.first?.pattern
      }
      if let branch = parent.as(IfExprSyntax.self), child.id == branch.body.id {
        for condition in branch.conditions {
          if
            case .matchingPattern(let match) = condition.condition,
            match.initializer.value.words == [action]
          {
            return match.pattern
          }
        }
      }
      child = parent
    }
    return nil
  }
}

// MARK: - LocalBindingNames

private final class LocalBindingNames: SyntaxVisitor {
  var declared = Set<String>()

  override func visit(_ node: IdentifierPatternSyntax) -> SyntaxVisitorContinueKind {
    declared.insert(node.identifier.text)
    return .skipChildren
  }

  override func visit(_: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  override func visit(_: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }
}
