// Created by avdn-dev.

import SwiftSyntax

extension UsageVisitor {

  // MARK: Internal

  func checkLazyView(_ view: StructDeclSyntax) {
    guard
      view.attributes.contains(where: { element in
        guard let attribute = element.as(AttributeSyntax.self) else { return false }
        return types.matches(attribute.attributeName.words, module: "VISOR", name: "LazyViewModel")
      })
    else { return }

    checkLazyExtensions(of: view)
    checkLazyMembers(view.memberBlock)
  }

  func checkLazyMembers(_ block: MemberBlockSyntax) {
    for member in block.members {
      if let method = member.decl.as(FunctionDeclSyntax.self) {
        if method.name.text == "readyContent" {
          report(
            Syntax(method.name),
            "removed-ready-content",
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
        types.matches(call.calledExpression.words, module: "SwiftUI", name: "Binding"),
        let get = call.arguments.first(where: { $0.label?.text == "get" })?.expression.as(ClosureExprSyntax.self),
        let read = singleExpression(get.statements)?.as(MemberAccessExprSyntax.self),
        isPreparedInput(read.base, named: "state") ||
        (read.base?.as(MemberAccessExprSyntax.self).map {
          $0.declName.baseName.text == "state" && isPreparedInput($0.base, named: "viewModel")
        } == true),
        let setter = call.arguments.first(where: { $0.label?.text == "set" })?.expression.as(ClosureExprSyntax.self),
        let input = forwardedInput(setter),
        let action = dispatchArgument(setter)?.as(FunctionCallExprSyntax.self),
        let member = action.calledExpression.as(MemberAccessExprSyntax.self), member.base == nil,
        action.arguments.count == 1, action.arguments.first?.expression.words == [input]
      else { continue }
      warn(
        Syntax(call.calledExpression),
        "prefer-state-binding",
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
      warn(
        Syntax(closure),
        "prefer-action-sender",
        "Consider accepting the generated action sender in the child view when actions should follow presentation readiness.",
      )
    }
  }

  /// A second model of the same type can have its own observation lifetime.
  private func checkHostedBindings(_ usage: ReadyInputUsage) {
    func isHosted(_ value: ExprSyntax?) -> Bool {
      isPreparedInput(value, named: "viewModel")
    }

    for access in usage.bindingAccesses where isHosted(access.base) {
      report(
        Syntax(access.declName),
        "unguarded-lazy-bindings",
        "Use the generated bindings property to reject writes after this observation session ends.",
      )
    }
    for call in usage.constructions {
      guard isHosted(call.arguments.first?.expression) else { continue }
      var constructor = call.calledExpression
      if
        let member = constructor.as(MemberAccessExprSyntax.self), member.declName.baseName.text == "init",
        let base = member.base
      {
        constructor = base
      }
      if let generic = constructor.as(GenericSpecializationExprSyntax.self) { constructor = generic.expression }
      guard types.matches(constructor.words, module: "VISOR", name: "ViewModelBindings") else { continue }
      report(
        Syntax(call.calledExpression),
        "unguarded-lazy-bindings",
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
    if node.arguments.first?.label?.text == "get" { bindings.append(node) }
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
  guard
    signature.capture == nil, case .simpleInput(let parameters) = signature.parameterClause,
    parameters.count == 1, let name = parameters.first?.name.text, name != "_"
  else { return nil }
  return name
}

private func dispatchArgument(_ closure: ClosureExprSyntax) -> ExprSyntax? {
  guard
    let call = singleExpression(closure.statements)?.as(FunctionCallExprSyntax.self),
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
