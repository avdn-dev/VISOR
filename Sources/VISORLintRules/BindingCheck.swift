// Created by avdn-dev.

import SwiftSyntax

extension UsageVisitor {

  // MARK: Internal

  func checkBindingRedispatch(_ assignment: SequenceExprSyntax) {
    guard
      types.modules.contains("VISOR"),
      let lhs = assignment.elements.first,
      let operatorElement = assignment.elements.dropFirst().first,
      isMutatingAssignmentOperator(operatorElement),
      let path = memberPath(lhs),
      path.suffix(3).first == "bindings", path.last == "wrappedValue",
      path.count == 3 || (path.count == 4 && path.first == "self"),
      let handler = assignment.nearest(FunctionDeclSyntax.self),
      handler.name.text == "handle", handler.signature.parameterClause.parameters.count == 1,
      handler.parent?.is(MemberBlockItemSyntax.self) == true,
      !handler.modifiers.contains(where: { ["static", "class"].contains($0.name.text) }),
      let parameter = handler.signature.parameterClause.parameters.first,
      parameter.firstName.text == "_",
      let modelName = enclosingModelName(of: handler, in: types),
      ["Action", "Self.Action", "\(modelName).Action"].contains(parameter.type.trimmedDescription),
      let body = handler.body,
      let actionName = (parameter.secondName ?? parameter.firstName).text as String?,
      let patterns = matchingPatterns(for: actionName, at: assignment, in: body),
      let actions = actionEnum(for: modelName, from: handler)
    else { return }
    let field = path[path.count - 2]
    if isShadowedInScope(actionName, at: assignment) {
      // `actionName` is always the handler parameter, so check only deeper scopes inside `body`.
      if isShadowedInsideBody(actionName, at: assignment, body: body) { return }
    }
    if path.first == "bindings", isShadowedInsideBody("bindings", at: assignment, body: body) { return }
    let caseNames = patterns.compactMap { pattern -> String? in
      let words = Array(pattern.words.drop(while: { $0 == "let" || $0 == "var" }))
      guard words.first == ".", words.count >= 2 else { return nil }
      return words[1]
    }
    guard !caseNames.isEmpty else { return }
    let bound = actions.memberBlock.members.compactMap { $0.decl.as(EnumCaseDeclSyntax.self) }.contains { declaration in
      guard
        declaration.elements.count == 1,
        let name = declaration.elements.first?.name.text,
        caseNames.contains(name)
      else { return false }
      return declaration.attributes.contains {
        guard
          let attribute = $0.as(AttributeSyntax.self),
          types.matches(attribute.attributeName.words, at: attribute, module: "VISOR", name: "StateBinding"),
          case .argumentList(let arguments) = attribute.arguments
        else { return false }
        return arguments.first?.expression.words == ["\\", "State", ".", field]
      }
    }
    if bound {
      emit(
        Syntax(lhs),
        .recursiveStateBinding,
        "Use updateState to commit this field. Writing its binding dispatches the same action again.",
      )
    }
  }

  // MARK: Private

  private func isMutatingAssignmentOperator(_ expression: ExprSyntax) -> Bool {
    if expression.is(AssignmentExprSyntax.self) { return true }
    guard let op = expression.as(BinaryOperatorExprSyntax.self)?.operator.text else { return false }
    return ["+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>="].contains(op)
  }

  private func actionEnum(for modelName: String, from node: some SyntaxProtocol) -> EnumDeclSyntax? {
    if let model = node.nearest(ClassDeclSyntax.self), model.name.text == modelName {
      return model.memberBlock.members.compactMap { $0.decl.as(EnumDeclSyntax.self) }
        .first { $0.name.text == "Action" }
    }
    guard let file = node.root.as(SourceFileSyntax.self) else { return nil }
    for statement in file.statements {
      if
        let model = statement.item.as(ClassDeclSyntax.self), model.name.text == modelName,
        let found = model.memberBlock.members.compactMap({ $0.decl.as(EnumDeclSyntax.self) })
          .first(where: { $0.name.text == "Action" })
      {
        return found
      }
      if
        let ext = statement.item.as(ExtensionDeclSyntax.self),
        ext.extendedType.words == [modelName],
        let found = ext.memberBlock.members.compactMap({ $0.decl.as(EnumDeclSyntax.self) })
          .first(where: { $0.name.text == "Action" })
      {
        return found
      }
    }
    return nil
  }

  private func matchingPatterns(
    for action: String,
    at assignment: SequenceExprSyntax,
    in body: CodeBlockSyntax,
  ) -> [PatternSyntax]? {
    var child = Syntax(assignment)
    while let parent = child.parent, parent.id != body.id {
      if parent.is(ClosureExprSyntax.self) || parent.is(FunctionDeclSyntax.self) { return nil }
      if
        let branch = parent.as(SwitchCaseSyntax.self),
        branch.nearest(SwitchExprSyntax.self)?.subject.words == [action],
        case .case(let label) = branch.label
      {
        return label.caseItems.map(\.pattern)
      }
      if let branch = parent.as(IfExprSyntax.self), child.id == branch.body.id {
        for condition in branch.conditions {
          if
            case .matchingPattern(let match) = condition.condition,
            match.initializer.value.words == [action]
          {
            return [match.pattern]
          }
        }
      }
      child = parent
    }
    return nil
  }

  private func isShadowedInsideBody(_ name: String, at node: some SyntaxProtocol, body: CodeBlockSyntax) -> Bool {
    let position = node.positionAfterSkippingLeadingTrivia
    var current = node.parent
    while let ancestor = current {
      if let items = ancestor.as(CodeBlockItemListSyntax.self) {
        for item in items.reversed() where item.endPosition <= position {
          if
            let variable = item.item.as(VariableDeclSyntax.self),
            variable.bindings.contains(where: { $0.pattern.words.contains(name) })
          {
            return true
          }
        }
      }
      if ancestor.id == body.id { return false }
      current = ancestor.parent
    }
    return false
  }
}
