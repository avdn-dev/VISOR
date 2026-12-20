// Created by avdn-dev.

import SwiftSyntax

/// Only advise on a single dispatch to the model that opened this scope.
/// Moving an argument out of the operation can change its evaluation time.
func checkActionCompletion(
  in operation: ClosureExprSyntax,
  model: String,
  warn: (Syntax, String, String) -> Void,
) {
  guard operation.statements.count == 1, let item = operation.statements.first?.item else { return }
  if
    let assignment = item.as(SequenceExprSyntax.self),
    assignment.elements.count == 3, assignment.elements.first?.is(DiscardAssignmentExprSyntax.self) == true,
    assignment.elements.dropFirst().first?.is(AssignmentExprSyntax.self) == true,
    let dispatch = assignment.elements.last?.as(FunctionCallExprSyntax.self),
    memberPath(dispatch.calledExpression) == [model, "handle"], dispatch.arguments.count == 1,
    dispatch.arguments.first?.label == nil
  {
    warn(
      Syntax(dispatch),
      "discarded-action-completion",
      "Use perform(action) to wait for completion. Keep the discard when testing work still in progress.",
    )
  } else if
    let awaited = item.as(AwaitExprSyntax.self),
    let wait = awaited.expression.as(FunctionCallExprSyntax.self),
    wait.arguments.isEmpty, wait.trailingClosure == nil,
    let member = wait.calledExpression.as(MemberAccessExprSyntax.self), member.declName.baseName.text == "wait",
    let dispatch = member.base?.as(FunctionCallExprSyntax.self),
    memberPath(dispatch.calledExpression) == [model, "handle"], dispatch.arguments.count == 1,
    dispatch.trailingClosure == nil, let action = dispatch.arguments.first, action.label == nil,
    let value = action.expression.as(MemberAccessExprSyntax.self), value.base == nil
  {
    warn(
      Syntax(dispatch),
      "prefer-direct-perform",
      "Use perform(\(value.trimmedDescription)) to dispatch the action and wait for its completion.",
    )
  }
}

// MARK: - TestScopeMutation

final class TestScopeMutation: SyntaxVisitor {

  // MARK: Lifecycle

  init(model: String, handle: String) {
    names = [model, handle]
    super.init(viewMode: .sourceAccurate)
  }

  // MARK: Internal

  var found = false

  override func visit(_ pattern: IdentifierPatternSyntax) -> SyntaxVisitorContinueKind {
    if names.contains(pattern.identifier.text) { found = true }
    return .skipChildren
  }

  override func visit(_ sequence: SequenceExprSyntax) -> SyntaxVisitorContinueKind {
    if
      let base = sequence.elements.first?.as(DeclReferenceExprSyntax.self), names.contains(base.baseName.text),
      sequence.elements.dropFirst().first?.is(AssignmentExprSyntax.self) == true
    { found = true }
    return .visitChildren
  }

  override func visit(_ argument: InOutExprSyntax) -> SyntaxVisitorContinueKind {
    if let base = argument.expression.as(DeclReferenceExprSyntax.self), names.contains(base.baseName.text) {
      found = true
    }
    return .skipChildren
  }

  // MARK: Private

  private let names: Set<String>

}
