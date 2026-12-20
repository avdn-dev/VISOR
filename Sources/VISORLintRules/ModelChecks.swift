// Created by avdn-dev.

import SwiftSyntax

extension UsageVisitor {

  // MARK: Internal

  /// Restrict the suggestion to a signature and body the macro can reproduce.
  /// Derived values, custom State construction and access policy stay authored.
  func checkModelInitialisation(_ model: ClassDeclSyntax) {
    let members = model.memberBlock.members
    let initialisers = members.compactMap { $0.decl.as(InitializerDeclSyntax.self) }
    let access = model.modifiers.contains { $0.name.text == "public" } ? ["public"] : []
    guard
      initialisers.count == 1, let initialiser = initialisers.first,
      initialiser.modifiers.words == access, initialiser.attributes.isEmpty,
      initialiser.optionalMark == nil, initialiser.signature.effectSpecifiers == nil,
      initialiser.genericParameterClause == nil, initialiser.genericWhereClause == nil,
      let body = initialiser.body,
      !members.contains(where: { $0.decl.is(IfConfigDeclSyntax.self) }),
      let state = members.compactMap({ $0.decl.as(ClassDeclSyntax.self) }).first(where: { $0.name.text == "State" }),
      hasDefaultState(state)
    else { return }

    var dependencies = [(name: String, type: [String])]()
    var hasState = false
    for member in members {
      guard let variable = member.decl.as(VariableDeclSyntax.self) else { continue }
      if variable.modifiers.contains(where: { ["static", "class"].contains($0.name.text) }) { continue }
      for field in variable.bindings where field.initializer == nil && field.accessorBlock == nil {
        guard
          variable.bindingSpecifier.text == "let",
          let name = field.pattern.as(IdentifierPatternSyntax.self)?.identifier.text,
          let type = field.typeAnnotation?.type
        else { return }
        if name == "state" {
          guard type.words == ["State"] else { return }
          hasState = true
        } else {
          guard !type.words.contains("->") else { return }
          dependencies.append((name, type.words))
        }
      }
    }

    let parameters = initialiser.signature.parameterClause.parameters
    guard hasState, parameters.count == dependencies.count, body.statements.count == dependencies.count + 1 else { return }
    for (parameter, dependency) in zip(parameters, dependencies) {
      guard
        parameter.firstName.text == dependency.name, parameter.secondName == nil,
        parameter.defaultValue == nil, parameter.ellipsis == nil, parameter.type.words == dependency.type,
        parameter.attributes.isEmpty, parameter.modifiers.isEmpty
      else { return }
    }
    for (statement, dependency) in zip(body.statements, dependencies) {
      guard statement.item.words == ["self", ".", dependency.name, "=", dependency.name] else { return }
    }
    guard
      let last = body.statements.last?.item.words,
      last == ["self", ".", "state", "=", "State", "(", ")"] || last == ["state", "=", "State", "(", ")"]
    else { return }
    warn(
      Syntax(initialiser.initKeyword),
      "prefer-synthesised-initialisation",
      "@ViewModel can synthesise this initialiser from the stored dependencies and default State.",
    )
  }

  func checkSourceIteration(_ loop: ForStmtSyntax) {
    guard
      loop.awaitKeyword != nil, let model = loop.nearest(ClassDeclSyntax.self), isModel(model),
      let field = binding(of: loop.sequence), let type = field.typeAnnotation?.type,
      field.nearest(VariableDeclSyntax.self)?.parent?.is(MemberBlockItemSyntax.self) == true,
      types.matches(Array(type.words.prefix { $0 != "<" }), module: "VISORObservation", name: "ObservationSource")
    else { return }
    warn(
      Syntax(loop.forKeyword),
      "prefer-declarative-observation",
      "Consider @Bound or @Reaction for model state that follows this observation source.",
    )
  }

  func checkTaskReplacement(_ assignment: SequenceExprSyntax) {
    guard
      assignment.elements.count == 3, assignment.elements.dropFirst().first?.is(AssignmentExprSyntax.self) == true,
      let task = assignment.elements.last?.as(FunctionCallExprSyntax.self),
      task.calledExpression.words == ["Task"], !types.declaredTypes.contains("Task"),
      let lhs = assignment.elements.first, let field = binding(of: lhs),
      field.typeAnnotation?.type.words == ["Task", "<", "Void", ",", "Never", ">", "?"],
      field.nearest(VariableDeclSyntax.self)?.parent?.is(MemberBlockItemSyntax.self) == true,
      let model = assignment.nearest(ClassDeclSyntax.self), isModel(model),
      let function = assignment.nearest(FunctionDeclSyntax.self), function.name.text != "handle",
      let item = assignment.parent?.as(CodeBlockItemSyntax.self), let list = item.parent?.as(CodeBlockItemListSyntax.self),
      let previous = list.prefix(while: { $0.id != item.id }).last,
      previous.item.words == lhs.words + ["?", ".", "cancel", "(", ")"]
    else { return }
    warn(
      Syntax(task.calledExpression),
      "prefer-effect-owner",
      "Consider a retained LatestEffect if each submission is meant to replace the previous task.",
    )
  }

  func isModel(_ model: ClassDeclSyntax) -> Bool {
    model.attributes.contains { element in
      guard let attribute = element.as(AttributeSyntax.self) else { return false }
      return types.matches(attribute.attributeName.words, module: "VISOR", name: "ViewModel")
    }
  }

  // MARK: Private

  private func hasDefaultState(_ state: ClassDeclSyntax) -> Bool {
    for member in state.memberBlock.members {
      if member.decl.is(InitializerDeclSyntax.self) || member.decl.is(IfConfigDeclSyntax.self) { return false }
      guard let variable = member.decl.as(VariableDeclSyntax.self) else { continue }
      for field in variable.bindings where field.initializer == nil && field.accessorBlock == nil {
        if variable.bindingSpecifier.text != "var" || field.typeAnnotation?.type.is(OptionalTypeSyntax.self) != true {
          return false
        }
      }
    }
    return true
  }
}
