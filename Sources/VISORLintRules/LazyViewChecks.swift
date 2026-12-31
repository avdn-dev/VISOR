// Created by avdn-dev.

import SwiftSyntax

extension UsageVisitor {

  // MARK: Internal

  func checkLazyView(_ view: StructDeclSyntax) {
    guard
      view.attributes.contains(where: { element in
        guard let attribute = element.as(AttributeSyntax.self) else { return false }
        return types.matches(attribute.attributeName.words, at: attribute, module: "VISOR", name: "LazyViewModel")
      })
    else { return }

    checkLazyExtensions(of: view)
    checkLazyMembers(view.memberBlock)
  }

  func checkLazyMembers(_ block: MemberBlockSyntax) {
    for member in block.members {
      if let method = member.decl.as(FunctionDeclSyntax.self) {
        if method.name.text == "readyContent" {
          emit(
            Syntax(method.name),
            .removedReadyContent,
            "Move readyContent into body. Use state, bindings, send and viewModel directly.",
          )
        } else if let body = method.body {
          checkPreparedInputs(body.statements)
        }
      }
      if let property = member.decl.as(VariableDeclSyntax.self) {
        for binding in property.bindings {
          if binding.pattern.words == ["pendingContent"] { checkPendingContent(binding) }
          if let statements = getterStatements(binding) {
            checkPreparedInputs(statements)
          }
        }
      }
    }
  }

  // MARK: Private

  private func checkPreparedInputs(_ body: CodeBlockItemListSyntax) {
    let usage = ReadyInputUsage(viewMode: .sourceAccurate)
    usage.includeIdioms = includeIdioms
    usage.walk(body)
    checkHostedBindings(usage)
    for call in usage.bindings {
      guard
        types.matches(constructorTypeWords(call), at: call, module: "SwiftUI", name: "Binding"),
        let (get, setter) = bindingAccessors(for: call),
        let read = singleExpression(get.statements)?.as(MemberAccessExprSyntax.self),
        isPreparedInput(read.base, named: "state") ||
        (read.base?.as(MemberAccessExprSyntax.self).map {
          $0.declName.baseName.text == "state" && isPreparedInput($0.base, named: "viewModel")
        } == true),
        let input = forwardedInput(setter),
        let action = dispatchArgument(setter)?.as(FunctionCallExprSyntax.self),
        let member = action.calledExpression.as(MemberAccessExprSyntax.self), member.base == nil,
        action.arguments.count == 1, action.arguments.first?.expression.words == [input]
      else { continue }
      emit(
        Syntax(call.calledExpression),
        .preferStateBinding,
        "Consider @StateBinding for this action and use the generated bindings property.",
      )
    }

    guard includeIdioms else { return }
    for argument in usage.actionInputs {
      guard
        let closure = argument.expression.as(ClosureExprSyntax.self),
        let input = forwardedInput(closure),
        dispatchArgument(closure)?.words == [input]
      else { continue }
      emit(
        Syntax(closure),
        .preferActionSender,
        "Consider accepting the generated action sender in the child view when actions should follow presentation readiness.",
      )
    }
  }

  private func bindingAccessors(for call: FunctionCallExprSyntax) -> (get: ClosureExprSyntax, set: ClosureExprSyntax)? {
    let labelledGet = call.arguments.first(where: { $0.label?.text == "get" })?.expression.as(ClosureExprSyntax.self)
    let labelledSet = call.arguments.first(where: { $0.label?.text == "set" })?.expression.as(ClosureExprSyntax.self)
    if let labelledGet, let labelledSet {
      return (labelledGet, labelledSet)
    }
    if let labelledGet, labelledSet == nil, let trailingSet = call.trailingClosure, call.additionalTrailingClosures.isEmpty {
      return (labelledGet, trailingSet)
    }
    if
      labelledGet == nil, labelledSet == nil, call.arguments.isEmpty,
      let trailingGet = call.trailingClosure,
      let trailingSet = call.additionalTrailingClosures.first(where: { $0.label.text == "set" })?.closure
    {
      return (trailingGet, trailingSet)
    }
    return nil
  }

  /// A second model of the same type can have its own observation lifetime.
  private func checkHostedBindings(_ usage: ReadyInputUsage) {
    func isHosted(_ value: ExprSyntax?) -> Bool {
      isPreparedInput(value, named: "viewModel")
    }

    for access in usage.bindingAccesses where isHosted(access.base) {
      emit(
        Syntax(access.declName),
        .unguardedLazyBindings,
        "Use the generated bindings property to reject writes after this observation session ends.",
      )
    }
    for call in usage.constructions {
      guard isHosted(call.arguments.first?.expression) else { continue }
      guard types.matches(constructorTypeWords(call), at: call, module: "VISOR", name: "ViewModelBindings") else { continue }
      emit(
        Syntax(call.calledExpression),
        .unguardedLazyBindings,
        "Use the generated bindings property instead of constructing bindings for the hosted model.",
      )
    }
  }
}

// MARK: - ReadyInputUsage

private final class ReadyInputUsage: SyntaxVisitor {
  var includeIdioms = false
  var bindingAccesses = [MemberAccessExprSyntax]()
  var constructions = [FunctionCallExprSyntax]()
  var actionInputs = [LabeledExprSyntax]()
  var bindings = [FunctionCallExprSyntax]()

  override func visit(_ node: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
    if node.declName.baseName.text == "bindings" { bindingAccesses.append(node) }
    return .visitChildren
  }

  override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    if
      node.arguments.first?.label?.text == "get" ||
      (node.arguments.isEmpty && node.trailingClosure != nil &&
        node.additionalTrailingClosures.contains { $0.label.text == "set" })
    {
      bindings.append(node)
    }
    if node.arguments.count == 1, node.arguments.first?.label == nil { constructions.append(node) }
    guard includeIdioms else { return .visitChildren }
    for argument in node.arguments where ["onAction", "send", "dispatch"].contains(argument.label?.text) {
      actionInputs.append(argument)
    }
    return .visitChildren
  }

  override func visit(_: MemberBlockSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

}

private func forwardedInput(_ closure: ClosureExprSyntax) -> String? {
  guard let signature = closure.signature else { return "$0" }
  guard signature.capture == nil, let clause = signature.parameterClause else { return nil }
  switch clause {
  case .simpleInput(let parameters):
    guard parameters.count == 1, let name = parameters.first?.name.text, name != "_" else { return nil }
    return name

  case .parameterClause(let parameters):
    guard
      parameters.parameters.count == 1,
      let parameter = parameters.parameters.first
    else { return nil }
    let name = (parameter.secondName ?? parameter.firstName).text
    return name == "_" ? nil : name

  @unknown default:
    return nil
  }
}

private func dispatchArgument(_ closure: ClosureExprSyntax) -> ExprSyntax? {
  guard let expression = singleExpression(closure.statements) else { return nil }
  let candidate: ExprSyntax =
    if
      let assignment = expression.as(SequenceExprSyntax.self),
      assignment.elements.count == 3,
      assignment.elements.first?.is(DiscardAssignmentExprSyntax.self) == true,
      assignment.elements.dropFirst().first?.is(AssignmentExprSyntax.self) == true,
      let rhs = assignment.elements.last
    {
      rhs
    } else {
      expression
    }
  guard
    let call = candidate.as(FunctionCallExprSyntax.self),
    call.arguments.count == 1, let argument = call.arguments.first, argument.label == nil
  else { return nil }
  if isPreparedInput(call.calledExpression, named: "send") { return argument.expression }
  if
    let method = call.calledExpression.as(MemberAccessExprSyntax.self),
    method.declName.baseName.text == "handle", isPreparedInput(method.base, named: "viewModel")
  { return argument.expression }
  return nil
}

/// Generated members have no source declaration. Stop at an explicit local
/// binding or any pattern that might shadow the implicit member.
private func isPreparedInput(_ value: ExprSyntax?, named name: String) -> Bool {
  guard let value, let path = memberPath(value) else { return false }
  if path == ["self", name] { return true }
  guard path == [name] else { return false }
  return declaration(of: value, implicitMember: name) != nil
}
