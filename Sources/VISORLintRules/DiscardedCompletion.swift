// Created by avdn-dev.

import SwiftSyntax

/// Only advise on a single dispatch to the model that opened this scope.
/// Moving an argument out of the operation can change its evaluation time.
func checkActionCompletion(
  in operation: ClosureExprSyntax,
  model: [String],
  capturesResult: Bool,
  emit: (Syntax, LintRule, String) -> Void,
) {
  guard operation.statements.count == 1, let item = operation.statements.first?.item else { return }
  let target = model + ["handle"]
  if
    let assignment = item.as(SequenceExprSyntax.self),
    assignment.elements.count == 3, assignment.elements.first?.is(DiscardAssignmentExprSyntax.self) == true,
    assignment.elements.dropFirst().first?.is(AssignmentExprSyntax.self) == true,
    let dispatch = assignment.elements.last?.as(FunctionCallExprSyntax.self),
    memberPath(dispatch.calledExpression) == target, dispatch.arguments.count == 1,
    dispatch.arguments.first?.label == nil
  {
    emit(
      Syntax(dispatch),
      .discardedActionCompletion,
      "Use perform(action) to wait for completion. Keep the discard when testing work still in progress.",
    )
  } else if
    !capturesResult,
    let dispatch = item.as(FunctionCallExprSyntax.self),
    memberPath(dispatch.calledExpression) == target, dispatch.arguments.count == 1,
    dispatch.arguments.first?.label == nil
  {
    emit(
      Syntax(dispatch),
      .discardedActionCompletion,
      "Use perform(action) to wait for completion. Keep the discard when testing work still in progress.",
    )
  } else if
    let awaited = item.as(AwaitExprSyntax.self),
    let wait = awaited.expression.as(FunctionCallExprSyntax.self),
    wait.arguments.isEmpty, wait.trailingClosure == nil,
    let member = wait.calledExpression.as(MemberAccessExprSyntax.self), member.declName.baseName.text == "wait",
    let dispatch = member.base?.as(FunctionCallExprSyntax.self),
    memberPath(dispatch.calledExpression) == target, dispatch.arguments.count == 1,
    dispatch.trailingClosure == nil, let action = dispatch.arguments.first, action.label == nil,
    let value = action.expression.as(MemberAccessExprSyntax.self), value.base == nil
  {
    emit(
      Syntax(dispatch),
      .preferDirectPerform,
      "Use perform(\(value.trimmedDescription)) to dispatch the action and wait for its completion.",
    )
  }
}

// MARK: - TestScopeMutation

final class TestScopeMutation: SyntaxVisitor {

  // MARK: Lifecycle

  init(model: [String]?, handle: String?) {
    self.model = model
    self.handle = handle
    var roots = Set<String>()
    if let handle { roots.insert(handle) }
    if let first = model?.first { roots.insert(first) }
    rootNames = roots
    super.init(viewMode: .sourceAccurate)
  }

  // MARK: Internal

  var found = false

  override func visit(_: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
    nestedScopeDepth += 1
    return .visitChildren
  }

  override func visitPost(_: ClosureExprSyntax) {
    nestedScopeDepth -= 1
  }

  override func visit(_: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    nestedScopeDepth += 1
    return .visitChildren
  }

  override func visitPost(_: FunctionDeclSyntax) {
    nestedScopeDepth -= 1
  }

  override func visit(_: MemberBlockSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  override func visit(_ pattern: IdentifierPatternSyntax) -> SyntaxVisitorContinueKind {
    if nestedScopeDepth == 0, rootNames.contains(pattern.identifier.text) { found = true }
    return .skipChildren
  }

  override func visit(_ sequence: SequenceExprSyntax) -> SyntaxVisitorContinueKind {
    if
      let lhs = sequence.elements.first,
      sequence.elements.dropFirst().first?.is(AssignmentExprSyntax.self) == true,
      matchesTrackedPath(lhs)
    { found = true }
    return .visitChildren
  }

  override func visit(_ argument: InOutExprSyntax) -> SyntaxVisitorContinueKind {
    if matchesTrackedPath(argument.expression) {
      found = true
    }
    return .skipChildren
  }

  // MARK: Private

  private let model: [String]?
  private let handle: String?
  private let rootNames: Set<String>
  private var nestedScopeDepth = 0

  private func matchesTrackedPath(_ expression: ExprSyntax) -> Bool {
    guard let path = memberPath(expression) else { return false }
    if let handle, path == [handle] { return true }
    if let model, !path.isEmpty, path.count <= model.count, Array(model.prefix(path.count)) == path {
      return true
    }
    return false
  }
}
