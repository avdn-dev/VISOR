// Created by avdn-dev.

import SwiftSyntax

extension UsageVisitor {

  // MARK: Internal

  func checkEffectCapacity(_ call: FunctionCallExprSyntax) {
    guard
      call.arguments.count == 1, let argument = call.arguments.first,
      argument.label?.text == "capacity", isNonpositiveIntegerLiteral(argument.expression)
    else { return }
    let typeWords: [String]
    if
      let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.text == "init"
    {
      let binding = call.parent?.parent?.as(PatternBindingSyntax.self)
      typeWords = member.base?.words ?? binding?.typeAnnotation?.type.words ?? []
    } else {
      typeWords = call.calledExpression.words
    }
    guard types.matches(typeWords, module: "VISOR", name: "SerialEffectQueue") else { return }
    report(
      Syntax(argument.expression),
      "invalid-effect-capacity",
      "Use a positive SerialEffectQueue capacity or omit the capacity for an unbounded queue.",
    )
  }

  func checkEffect(_ call: FunctionCallExprSyntax, base: ExprSyntax, method: String) {
    let declaration = binding(of: base)
    let constructor = base.as(FunctionCallExprSyntax.self)
    let typeWords = constructor?.calledExpression.words ?? declaration?.typeAnnotation?.type.words ??
      declaration?.initializer?.value.as(FunctionCallExprSyntax.self)?.calledExpression.words ?? []
    let candidates = method == "enqueue"
      ? ["SerialEffectQueue"]
      : method == "runWithContext" ? ["LatestEffect"] : ["LatestEffect", "ConcurrentEffects"]
    guard candidates.contains(where: { types.matches(typeWords, module: "VISOR", name: $0) }) else { return }
    if constructor != nil {
      report(
        Syntax(base),
        "unretained-effect-owner",
        "Retain this effect owner before submitting work. Releasing it requests cancellation.",
      )
    }

    let operationArgument = call.arguments.first { $0.label?.text == "operation" }
    let operation = operationArgument == nil ? call.trailingClosure : operationArgument?.expression.as(ClosureExprSyntax.self)
    // With operation: supplied in parentheses, the first trailing closure is receive:.
    let receive = call.arguments.first(where: { $0.label?.text == "receive" })?.expression.as(ClosureExprSyntax.self) ??
      call.additionalTrailingClosures.first(where: { $0.label.text == "receive" })?.closure ??
      (operationArgument == nil ? nil : call.trailingClosure)
    let includesOwner = call.arguments.contains { $0.label?.text == "for" && $0.expression.words == ["self"] }
    if let declaration {
      checkLocalLifetime(declaration, call: call, base: base)
      checkDiscardedEffect(call)
    }
    for closure in [operation, receive].compactMap({ $0 }) {
      let visitor = EffectBody(viewMode: .sourceAccurate)
      visitor.walk(closure.statements)
      if
        closure.id == operation?.id,
        let model = call.nearest(ClassDeclSyntax.self), types.models.contains(model.name.text)
      {
        if method == "runWithContext" {
          checkIntermediateWrites(closure)
        } else if method == "enqueue", let read = visitor.queuedStateArgument {
          warn(
            Syntax(read),
            "queued-state-reread",
            "Capture the value before enqueue if each operation should use the state at submission.",
          )
        }
      }
      if includesOwner, let strongSelf = strongSelfCapture(in: closure, firstUse: visitor.selfUse) {
        report(
          strongSelf,
          "strong-effect-owner",
          "Capture required inputs and use the receiver's model parameter to preserve weak ownership.",
        )
      }
      guard let declaration, declaration.nearest(VariableDeclSyntax.self)?.bindingSpecifier.text == "let" else { continue }
      for wait in visitor.waits {
        if let receiver = wait.base, binding(of: receiver)?.id == declaration.id {
          report(
            Syntax(wait),
            "effect-waits-for-itself",
            "Await finish() outside this effect. The owner is waiting for this invocation to return.",
          )
        }
      }
      if method == "enqueue", closure.id == operation?.id, isUnboundedQueue(declaration) {
        var reported = Set<SyntaxIdentifier>()
        for submission in visitor.joinedSubmissions {
          guard
            let member = submission.calledExpression.as(MemberAccessExprSyntax.self),
            let receiver = member.base, binding(of: receiver)?.id == declaration.id,
            reported.insert(submission.id).inserted
          else { continue }
          report(
            Syntax(member.declName),
            "serial-effect-self-dependency",
            "Finish this operation before awaiting another submission to the same serial queue.",
          )
        }
      }
    }
  }

  // MARK: Private

  /// A bounded queue can reject an inner submission immediately. A factory
  /// can return a bounded queue even when its caller supplies no arguments.
  private func isUnboundedQueue(_ declaration: PatternBindingSyntax) -> Bool {
    guard
      let initialiser = declaration.initializer?.value.as(FunctionCallExprSyntax.self),
      initialiser.arguments.isEmpty
    else { return false }
    if let member = initialiser.calledExpression.as(MemberAccessExprSyntax.self), member.declName.baseName.text == "init" {
      return types.matches(
        member.base?.words ?? declaration.typeAnnotation?.type.words ?? [],
        module: "VISOR",
        name: "SerialEffectQueue",
      )
    }
    return types.matches(initialiser.calledExpression.words, module: "VISOR", name: "SerialEffectQueue")
  }

  /// Limit this to adjacent statements. A conditional or an intervening
  /// helper can check currentness or stop the operation.
  private func checkIntermediateWrites(_ operation: ClosureExprSyntax) {
    for (previous, next) in zip(operation.statements, operation.statements.dropFirst()) {
      guard
        let write = next.item.as(FunctionCallExprSyntax.self),
        [["self", ".", "updateState"], ["self", "?", ".", "updateState"]].contains(write.calledExpression.words),
        write.arguments.count == 2, write.arguments.last?.label?.text == "to"
      else { continue }
      var result = previous.item.as(ExprSyntax.self)
      if let local = previous.item.as(VariableDeclSyntax.self), local.bindings.count == 1 {
        result = local.bindings.first?.initializer?.value
      }
      if let attempt = result?.as(TryExprSyntax.self) { result = attempt.expression }
      guard result?.is(AwaitExprSyntax.self) == true else { continue }
      warn(
        Syntax(write.calledExpression),
        "stale-effect-commit",
        "Check the effect context for cancellation after awaiting and before writing state.",
      )
    }
  }

  /// Only diagnose a fresh owner when the very next statement returns the
  /// submission and the owner is never passed elsewhere, including captures.
  private func checkLocalLifetime(_ declaration: PatternBindingSyntax, call: FunctionCallExprSyntax, base: ExprSyntax) {
    guard
      let variable = declaration.nearest(VariableDeclSyntax.self), variable.bindingSpecifier.text == "let",
      variable.bindings.count == 1, let local = variable.parent?.as(CodeBlockItemSyntax.self),
      let siblings = local.parent?.as(CodeBlockItemListSyntax.self),
      let name = base.as(DeclReferenceExprSyntax.self)?.baseName.text,
      let initialiser = declaration.initializer?.value.as(FunctionCallExprSyntax.self),
      ["LatestEffect", "ConcurrentEffects", "SerialEffectQueue"].contains(where: {
        types.matches(initialiser.calledExpression.words, module: "VISOR", name: $0)
      }),
      let statement = call.nearest(ReturnStmtSyntax.self),
      let result = statement.expression, result.id == call.id ||
      (result.as(MemberAccessExprSyntax.self)?.base?.id == call.id &&
        result.as(MemberAccessExprSyntax.self)?.declName.baseName.text == "completion"),
      siblings.drop(while: { $0.id != local.id }).dropFirst().first?.item.id == statement.id,
      statement.words.count(where: { $0 == name }) == 1
    else { return }
    report(
      Syntax(base),
      "unretained-effect-owner",
      "Retain this effect owner for the operation's lifetime. Releasing the owner requests cancellation.",
    )
  }

  private func checkDiscardedEffect(_ call: FunctionCallExprSyntax) {
    guard
      let item = call.parent?.as(CodeBlockItemSyntax.self),
      let statements = item.parent?.as(CodeBlockItemListSyntax.self),
      let next = statements.drop(while: { $0.id != item.id }).dropFirst().first,
      let result = next.item.as(ReturnStmtSyntax.self)?.expression,
      [".completed", "ActionCompletion.completed", "VISOR.ActionCompletion.completed"].contains(result.trimmedDescription),
      let function = call.nearest(FunctionDeclSyntax.self), function.name.text == "handle",
      function.signature.parameterClause.parameters.count == 1,
      let parameter = function.signature.parameterClause.parameters.first, parameter.firstName.text == "_",
      function.parent?.is(MemberBlockItemSyntax.self) == true,
      !function.modifiers.contains(where: { ["class", "static"].contains($0.name.text) }),
      ["ActionCompletion", "VISOR.ActionCompletion"].contains(function.signature.returnClause?.type.trimmedDescription),
      let model = function.nearest(ClassDeclSyntax.self), types.models.contains(model.name.text),
      ["Action", "Self.Action", "\(model.name.text).Action"].contains(parameter.type.trimmedDescription),
      call.nearest(ClosureExprSyntax.self) == nil
    else { return }
    warn(
      Syntax(result),
      "unjoined-action-effect",
      "Return the submitted effect's completion if callers should wait for this work.",
    )
  }

  private func strongSelfCapture(in closure: ClosureExprSyntax, firstUse: Syntax?) -> Syntax? {
    let captures = closure.signature?.capture?.items
    for capture in captures ?? [] {
      // Match [self] and [owner = self], while allowing [service = self.service].
      let words = capture.words.filter { $0 != "," }
      if capture.specifier == nil, words == ["self"] || (words.count == 3 && words.suffix(2) == ["=", "self"]) {
        return Syntax(capture)
      }
    }
    if
      captures?.contains(where: {
        $0.specifier != nil && $0.words.filter { $0 != "," }.last == "self" && !$0.words.contains("=")
      }) == true { return nil }
    return firstUse
  }
}

// MARK: - EffectBody

private final class EffectBody: SyntaxVisitor {

  // MARK: Internal

  var selfUse: Syntax?
  var waits = [MemberAccessExprSyntax]()
  var joinedSubmissions = [FunctionCallExprSyntax]()
  var queuedStateArgument: MemberAccessExprSyntax?

  override func visit(_ expression: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
    if
      queuedStateArgument == nil, expression.parent?.is(LabeledExprSyntax.self) == true,
      let base = expression.base,
      base.is(MemberAccessExprSyntax.self),
      [["self", ".", "state"], ["self", "?", ".", "state"]].contains(base.words)
    { queuedStateArgument = expression }
    return .visitChildren
  }

  override func visit(_ expression: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
    if
      expression.baseName.text == "self", selfUse == nil,
      expression.parent?.as(MemberAccessExprSyntax.self)?.declName.id != expression.id
    { selfUse = Syntax(expression) }
    return .skipChildren
  }

  override func visit(_ awaitExpression: AwaitExprSyntax) -> SyntaxVisitorContinueKind {
    if
      let call = awaitExpression.expression.as(FunctionCallExprSyntax.self),
      call.arguments.isEmpty,
      let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.text == "finish"
    { waits.append(member) }
    if
      let handle = joinedHandle(awaitExpression.expression),
      let submission = handle.as(FunctionCallExprSyntax.self) ?? localSubmission(handle),
      submission.calledExpression.as(MemberAccessExprSyntax.self)?.declName.baseName.text == "enqueue"
    { joinedSubmissions.append(submission) }
    return .visitChildren
  }

  override func visit(_: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  override func visit(_: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  override func visit(_: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  override func visit(_: StructDeclSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  override func visit(_: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  override func visit(_: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  // MARK: Private

  private func joinedHandle(_ expression: ExprSyntax) -> ExprSyntax? {
    if let result = expression.as(MemberAccessExprSyntax.self), result.declName.baseName.text == "result" {
      return result.base
    }
    guard
      let call = expression.as(FunctionCallExprSyntax.self), call.arguments.isEmpty,
      let member = call.calledExpression.as(MemberAccessExprSyntax.self)
    else { return nil }
    if member.declName.baseName.text == "value" { return member.base }
    if
      member.declName.baseName.text == "wait",
      let completion = member.base?.as(MemberAccessExprSyntax.self), completion.declName.baseName.text == "completion"
    { return completion.base }
    return nil
  }

  private func localSubmission(_ expression: ExprSyntax) -> FunctionCallExprSyntax? {
    guard
      let local = binding(of: expression),
      local.nearest(VariableDeclSyntax.self)?.bindingSpecifier.text == "let",
      local.nearest(ClosureExprSyntax.self)?.id == expression.nearest(ClosureExprSyntax.self)?.id
    else { return nil }
    return local.initializer?.value.as(FunctionCallExprSyntax.self)
  }

}
