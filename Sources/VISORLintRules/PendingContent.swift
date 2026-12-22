// Created by avdn-dev.

import SwiftSyntax

extension UsageVisitor {

  // MARK: Internal

  func checkPendingContent(_ binding: PatternBindingSyntax) {
    if let value = binding.initializer?.value {
      reportEmptyPendingContent(emptyBranch(value))
    } else if let body = getterStatements(binding) {
      reportEmptyPendingContent(emptyBranch(body, at: Syntax(binding.pattern)))
    }
  }

  func checkInlinePendingContent(_ binding: PatternBindingSyntax) {
    guard let body = getterStatements(binding) else { return }
    let visitor = InlinePendingBuilders(viewMode: .sourceAccurate)
    visitor.walk(body)
    for closure in visitor.builders {
      reportEmptyPendingContent(emptyBranch(closure.statements, at: Syntax(closure.leftBrace)))
    }
  }

  // MARK: Private

  private func reportEmptyPendingContent(_ node: Syntax?) {
    guard let node else { return }
    report(
      node,
      "empty-pending-content",
      "Empty pending content can prevent the lazy model from starting. Use Color.clear or ProgressView() instead.",
    )
  }

  /// A sibling can keep the host mounted. Multiple children must all be
  /// unconditionally empty because their conditions might be complementary.
  private func emptyBranch(_ body: CodeBlockItemListSyntax, at location: Syntax, onlyChild: Bool = true) -> Syntax? {
    // Filtering a syntax collection directly would move the source locations.
    let views = body.lazy.filter { !$0.item.is(VariableDeclSyntax.self) }
    if views.isEmpty { return location }
    let inspectBranches = onlyChild && views.count == 1
    var firstEmpty: Syntax?
    for view in views {
      guard
        let expression = resultExpression(view),
        let empty = emptyBranch(expression, onlyChild: inspectBranches)
      else { return nil }
      if firstEmpty == nil { firstEmpty = empty }
    }
    return firstEmpty
  }

  private func emptyBranch(_ expression: ExprSyntax, onlyChild: Bool = true) -> Syntax? {
    if onlyChild, let branch = expression.as(IfExprSyntax.self) {
      if branch.conditions.words != ["false"] {
        let empty = emptyBranch(branch.body.statements, at: Syntax(branch.body.leftBrace))
        if empty != nil || branch.conditions.words == ["true"] { return empty }
      }
      switch branch.elseBody {
      case .none: return Syntax(branch.ifKeyword)
      case .codeBlock(let block): return emptyBranch(block.statements, at: Syntax(block.leftBrace))
      case .ifExpr(let nested): return emptyBranch(ExprSyntax(nested))
      @unknown default: return nil
      }
    }
    if onlyChild, let selection = expression.as(SwitchExprSyntax.self) {
      for element in selection.cases {
        guard let branch = element.as(SwitchCaseSyntax.self) else { continue }
        if let empty = emptyBranch(branch.statements, at: Syntax(branch.label)) { return empty }
      }
    }
    guard let call = expression.as(FunctionCallExprSyntax.self) else { return nil }
    if
      let member = call.calledExpression.as(MemberAccessExprSyntax.self), let base = member.base,
      ["frame", "padding", "hidden", "opacity", "background"].contains(member.declName.baseName.text)
    {
      return emptyBranch(base, onlyChild: onlyChild)
    }
    guard var path = memberPath(call.calledExpression) else { return nil }
    if path.last == "init" { path.removeLast() }
    guard let name = path.last, path == ["SwiftUI", name] || (path == [name] && !types.declaredTypes.contains(name))
    else { return nil }
    switch name {
    case "EmptyView" where call.arguments.isEmpty && call.trailingClosure == nil:
      return Syntax(call)

    case "AnyView" where call.arguments.count == 1:
      return call.arguments.first.flatMap { emptyBranch($0.expression, onlyChild: onlyChild) }

    case "Group":
      // Group(subviews:transform:) can introduce its own children.
      let builder = call.arguments.isEmpty
        ? call.trailingClosure
        : call.arguments.first(where: { $0.label?.text == "content" })?.expression.as(ClosureExprSyntax.self)
      guard let builder else { return nil }
      return emptyBranch(builder.statements, at: Syntax(call), onlyChild: onlyChild)

    case "ForEach":
      guard let data = call.arguments.first?.expression else { return nil }
      if data.as(ArrayExprSyntax.self)?.elements.isEmpty == true { return Syntax(call) }
      if
        let range = data.as(SequenceExprSyntax.self)?.elements,
        let lower = range.first?.as(IntegerLiteralExprSyntax.self)?.literal.text,
        data.words == [lower, "..<", lower]
      { return Syntax(call) }
      return nil

    default:
      return nil
    }
  }
}

// MARK: - InlinePendingBuilders

private final class InlinePendingBuilders: SyntaxVisitor {
  var builders = [ClosureExprSyntax]()

  override func visit(_ call: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    guard
      let pending = call.additionalTrailingClosures.first(where: { $0.label.text == "pending" })?.closure ??
      call.arguments.first(where: { $0.label?.text == "pending" })?.expression.as(ClosureExprSyntax.self),
      let path = memberPath(call.calledExpression),
      path == ["self", "content"] || (path == ["content"] && declaration(of: call.calledExpression) == nil)
    else { return .visitChildren }
    builders.append(pending)
    return .skipChildren
  }

  override func visit(_ closure: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
    closure.signature?.parameterClause?.words.contains("content") == true ? .skipChildren : .visitChildren
  }

  override func visit(_: MemberBlockSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  override func visit(_: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }
}
