// Created by avdn-dev.

import SwiftSyntax

func checkDiscardedCompletions(in tree: SourceFileSyntax, report: @escaping (Syntax, String, String) -> Void) {
  let names = ObservationTestNames(viewMode: .sourceAccurate)
  names.walk(tree)
  guard names.importsVISORTesting else { return }
  DiscardedCompletionVisitor(unqualifiedObserve: !names.shadowsObserve, report: report).walk(tree)
}

// MARK: - ObservationTestNames

private final class ObservationTestNames: SyntaxVisitor {
  var importsVISORTesting = false
  var shadowsObserve = false

  override func visit(_ node: ImportDeclSyntax) -> SyntaxVisitorContinueKind {
    if node.path.first?.name.text == "VISORTesting" { importsVISORTesting = true }
    else if node.importKindSpecifier != nil, node.path.last?.name.text == "observe" { shadowsObserve = true }
    return .skipChildren
  }

  override func visit(_ token: TokenSyntax) -> SyntaxVisitorContinueKind {
    guard token.text == "observe", let parent = token.parent else { return .skipChildren }
    if
      parent.asProtocol(NamedDeclSyntax.self)?.name == token || parent.is(IdentifierPatternSyntax.self) ||
      parent.is(ClosureShorthandParameterSyntax.self) || parent.is(ClosureParameterSyntax.self) ||
      parent.is(FunctionParameterSyntax.self)
    { shadowsObserve = true }
    return .skipChildren
  }
}

// MARK: - DiscardedCompletionVisitor

private final class DiscardedCompletionVisitor: SyntaxVisitor {

  // MARK: Lifecycle

  init(unqualifiedObserve: Bool, report: @escaping (Syntax, String, String) -> Void) {
    self.unqualifiedObserve = unqualifiedObserve
    self.report = report
    super.init(viewMode: .sourceAccurate)
  }

  // MARK: Internal

  override func visit(_ call: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    let path = memberPath(call.calledExpression)
    guard
      path == ["VISORTesting", "observe"] || (unqualifiedObserve && path == ["observe"]),
      call.arguments.count == 1, let modelArgument = call.arguments.first, modelArgument.label == nil,
      let model = modelArgument.expression.as(DeclReferenceExprSyntax.self)?.baseName.text,
      let scope = call.trailingClosure, scope.signature?.capture == nil,
      case .simpleInput(let parameters) = scope.signature?.parameterClause, parameters.count == 1,
      let handle = parameters.first?.name.text, model != handle
    else { return .visitChildren }

    for statement in scope.statements {
      if
        let awaited = statement.item.as(AwaitExprSyntax.self),
        let perform = awaited.expression.as(FunctionCallExprSyntax.self),
        memberPath(perform.calledExpression) == [handle, "perform"], perform.arguments.isEmpty,
        let operation = perform.trailingClosure, operation.signature == nil, operation.statements.count == 1,
        let assignment = operation.statements.first?.item.as(SequenceExprSyntax.self),
        assignment.elements.count == 3, assignment.elements.first?.is(DiscardAssignmentExprSyntax.self) == true,
        assignment.elements.dropFirst().first?.is(AssignmentExprSyntax.self) == true,
        let dispatch = assignment.elements.last?.as(FunctionCallExprSyntax.self),
        memberPath(dispatch.calledExpression) == [model, "handle"], dispatch.arguments.count == 1,
        dispatch.arguments.first?.label == nil
      {
        report(
          Syntax(dispatch),
          "discarded-action-completion",
          "Use perform(action) when this test should wait for the action's asynchronous work.",
        )
        if dispatch.arguments.words.contains("&") { break }
        continue
      }
      // A later statement can refer to a different model or test handle.
      let mutation = TestScopeMutation(model: model, handle: handle)
      mutation.walk(statement.item)
      if mutation.found { break }
    }
    return .visitChildren
  }

  // MARK: Private

  private let unqualifiedObserve: Bool
  private let report: (Syntax, String, String) -> Void
}

// MARK: - TestScopeMutation

private final class TestScopeMutation: SyntaxVisitor {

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
