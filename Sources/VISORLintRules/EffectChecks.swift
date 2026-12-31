// Created by avdn-dev.

import SwiftSyntax

extension UsageVisitor {

  // MARK: Internal

  func checkEffectCapacity(_ call: FunctionCallExprSyntax) {
    guard
      call.arguments.count == 1, let argument = call.arguments.first,
      argument.label?.text == "capacity", isNonpositiveIntegerLiteral(argument.expression)
    else { return }
    let binding = call.parent?.parent?.as(PatternBindingSyntax.self)
    let typeWords = constructorTypeWords(call, annotatedType: binding?.typeAnnotation?.type)
    guard types.matches(typeWords, at: call, module: "VISOR", name: "SerialEffectQueue") else { return }
    emit(
      Syntax(argument.expression),
      .invalidEffectCapacity,
      "Use a positive SerialEffectQueue capacity or omit the capacity for an unbounded queue.",
    )
  }

  func checkEffect(_ call: FunctionCallExprSyntax, base: ExprSyntax, method: String) {
    let declaration = binding(of: base)
    let constructor = base.as(FunctionCallExprSyntax.self)
    let typeWords: [String] =
      if let constructor {
        constructorTypeWords(constructor)
      } else if let annotated = declaration?.typeAnnotation?.type {
        Array(annotated.words.prefix { $0 != "<" })
      } else if let initCall = declaration?.initializer?.value.as(FunctionCallExprSyntax.self) {
        constructorTypeWords(initCall)
      } else {
        []
      }
    let candidates = method == "enqueue"
      ? ["SerialEffectQueue"]
      : method == "runWithContext" ? ["LatestEffect"] : ["LatestEffect", "ConcurrentEffects"]
    guard candidates.contains(where: { types.matches(typeWords, at: call, module: "VISOR", name: $0) }) else { return }
    if constructor != nil {
      emit(
        Syntax(base),
        .unretainedEffectOwner,
        "Retain this effect owner before submitting work. Releasing it requests cancellation.",
      )
    }

    let operationArgument = call.arguments.first { $0.label?.text == "operation" }
    let receiveArgument = call.arguments.first { $0.label?.text == "receive" }
    let operation = operationArgument == nil ? call.trailingClosure : operationArgument?.expression.as(ClosureExprSyntax.self)
    // With operation: supplied in parentheses, the first trailing closure is receive:.
    let receive = receiveArgument?.expression.as(ClosureExprSyntax.self) ??
      call.additionalTrailingClosures.first(where: { $0.label.text == "receive" })?.closure ??
      (operationArgument == nil ? nil : call.trailingClosure)
    let includesOwner = call.arguments.contains { $0.label?.text == "for" && $0.expression.words == ["self"] }
    if let declaration {
      checkLocalLifetime(declaration, call: call, base: base)
      checkDiscardedEffect(call)
    }
    if includesOwner {
      for expression in [operationArgument?.expression, receiveArgument?.expression].compactMap({ $0 }) {
        if isBoundInstanceMethodReference(expression, in: call) {
          emit(
            Syntax(expression),
            .strongEffectOwner,
            "Capture required inputs and use the receiver's model parameter to preserve weak ownership.",
          )
        }
      }
    }
    for closure in [operation, receive].compactMap({ $0 }) {
      let visitor = EffectBody(viewMode: .sourceAccurate)
      visitor.walk(closure.statements)
      if
        closure.id == operation?.id,
        enclosingModelName(of: call, in: types) != nil
      {
        if method == "runWithContext" {
          checkIntermediateWrites(closure)
        } else if method == "enqueue", let read = visitor.queuedStateArgument {
          emit(
            Syntax(read),
            .queuedStateReread,
            "Capture the value before enqueue if each operation should use the state at submission.",
          )
        }
      }
      if includesOwner, let strongSelf = strongSelfCapture(in: closure, firstUse: visitor.selfUse) {
        emit(
          strongSelf,
          .strongEffectOwner,
          "Capture required inputs and use the receiver's model parameter to preserve weak ownership.",
        )
      }
      guard let declaration, declaration.nearest(VariableDeclSyntax.self)?.bindingSpecifier.text == "let" else { continue }
      for wait in visitor.waits {
        if let receiver = wait.base, binding(of: receiver)?.id == declaration.id {
          emit(
            Syntax(wait),
            .effectWaitsForItself,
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
          emit(
            Syntax(member.declName),
            .serialEffectSelfDependency,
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
    let typeWords = constructorTypeWords(initialiser, annotatedType: declaration.typeAnnotation?.type)
    return types.matches(typeWords, at: initialiser, module: "VISOR", name: "SerialEffectQueue")
  }

  /// Check adjacent await-then-updateState pairs across nested `do`/`if` blocks
  /// without crossing into nested closures or local declarations.
  private func checkIntermediateWrites(_ operation: ClosureExprSyntax) {
    let finder = IntermediateWriteFinder(viewMode: .sourceAccurate)
    finder.walk(operation.statements)
    for write in finder.writes {
      emit(
        Syntax(write.calledExpression),
        .staleEffectCommit,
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
        types.matches(
          constructorTypeWords(initialiser, annotatedType: declaration.typeAnnotation?.type),
          at: initialiser,
          module: "VISOR",
          name: $0,
        )
      }),
      let statement = call.nearest(ReturnStmtSyntax.self),
      let result = statement.expression, result.id == call.id ||
      (result.as(MemberAccessExprSyntax.self)?.base?.id == call.id &&
        result.as(MemberAccessExprSyntax.self)?.declName.baseName.text == "completion"),
      siblings.drop(while: { $0.id != local.id }).dropFirst().first?.item.id == statement.id,
      statement.words.count(where: { $0 == name }) == 1
    else { return }
    emit(
      Syntax(base),
      .unretainedEffectOwner,
      "Retain this effect owner for the operation's lifetime. Releasing the owner requests cancellation.",
    )
  }

  private func checkDiscardedEffect(_ call: FunctionCallExprSyntax) {
    guard
      let item = discardedStatementItem(for: call),
      let function = call.nearest(FunctionDeclSyntax.self), function.name.text == "handle",
      function.signature.parameterClause.parameters.count == 1,
      let parameter = function.signature.parameterClause.parameters.first, parameter.firstName.text == "_",
      function.parent?.is(MemberBlockItemSyntax.self) == true,
      !function.modifiers.contains(where: { ["class", "static"].contains($0.name.text) }),
      ["ActionCompletion", "VISOR.ActionCompletion"].contains(function.signature.returnClause?.type.trimmedDescription),
      let modelName = enclosingModelName(of: function, in: types),
      ["Action", "Self.Action", "\(modelName).Action"].contains(parameter.type.trimmedDescription),
      call.nearest(ClosureExprSyntax.self) == nil,
      let completed = followingCompletedReturn(after: item)
    else { return }
    emit(
      Syntax(completed),
      .unjoinedActionEffect,
      "Return the submitted effect's completion if callers should wait for this work.",
    )
  }

  private func discardedStatementItem(for call: FunctionCallExprSyntax) -> CodeBlockItemSyntax? {
    if let item = call.parent?.as(CodeBlockItemSyntax.self) {
      return item
    }
    if
      let sequence = call.parent?.parent?.as(SequenceExprSyntax.self),
      sequence.elements.count == 3,
      sequence.elements.first?.is(DiscardAssignmentExprSyntax.self) == true,
      sequence.elements.dropFirst().first?.is(AssignmentExprSyntax.self) == true,
      sequence.elements.last?.id == call.id,
      let item = sequence.parent?.as(CodeBlockItemSyntax.self)
    {
      return item
    }
    return nil
  }

  private func followingCompletedReturn(after item: CodeBlockItemSyntax) -> ExprSyntax? {
    var current = item
    while let statements = current.parent?.as(CodeBlockItemListSyntax.self) {
      let remaining = statements.drop(while: { $0.id != current.id }).dropFirst()
      if let next = remaining.first {
        guard
          let result = next.item.as(ReturnStmtSyntax.self)?.expression,
          [".completed", "ActionCompletion.completed", "VISOR.ActionCompletion.completed"].contains(result.trimmedDescription)
        else { return nil }
        return result
      }
      // Last statement in a switch case or if/else branch: continue to the enclosing switch/if.
      guard let container = statements.parent else { return nil }
      if
        let switchCase = container.as(SwitchCaseSyntax.self),
        let switchExpr = switchCase.nearest(SwitchExprSyntax.self),
        let enclosing = enclosingStatementItem(for: Syntax(switchExpr))
      {
        current = enclosing
        continue
      }
      if
        let block = container.as(CodeBlockSyntax.self),
        let ifExpr = block.nearest(IfExprSyntax.self),
        let enclosing = enclosingStatementItem(for: Syntax(ifExpr))
      {
        current = enclosing
        continue
      }
      return nil
    }
    return nil
  }

  private func enclosingStatementItem(for expression: Syntax) -> CodeBlockItemSyntax? {
    if let item = expression.parent?.as(CodeBlockItemSyntax.self) { return item }
    if let stmt = expression.parent?.as(ExpressionStmtSyntax.self) {
      return stmt.parent?.as(CodeBlockItemSyntax.self)
    }
    return nil
  }

  private func isBoundInstanceMethodReference(_ expression: ExprSyntax, in call: FunctionCallExprSyntax) -> Bool {
    guard !expression.is(ClosureExprSyntax.self), let path = memberPath(expression) else { return false }
    let methodName: String
    if path.count == 2, path[0] == "self" {
      methodName = path[1]
    } else if path.count == 1, !isShadowedInScope(path[0], at: expression) {
      methodName = path[0]
    } else {
      return false
    }
    guard let members = call.nearest(MemberBlockSyntax.self) else { return false }
    if hasInstanceMethod(named: methodName, in: members) { return true }
    guard
      let ownerName = enclosingTypeName(of: members),
      let file = call.root.as(SourceFileSyntax.self)
    else { return false }
    for statement in file.statements {
      if
        let cls = statement.item.as(ClassDeclSyntax.self),
        cls.name.text == ownerName,
        hasInstanceMethod(named: methodName, in: cls.memberBlock)
      {
        return true
      }
      if
        let ext = statement.item.as(ExtensionDeclSyntax.self),
        ext.extendedType.words == [ownerName],
        hasInstanceMethod(named: methodName, in: ext.memberBlock)
      {
        return true
      }
    }
    return false
  }

  private func hasInstanceMethod(named name: String, in members: MemberBlockSyntax) -> Bool {
    members.members.contains { member in
      guard let function = member.decl.as(FunctionDeclSyntax.self), function.name.text == name else { return false }
      return !function.modifiers.contains { ["static", "class"].contains($0.name.text) }
    }
  }

  private func enclosingTypeName(of members: MemberBlockSyntax) -> String? {
    guard let parent = members.parent else { return nil }
    if let cls = parent.as(ClassDeclSyntax.self) { return cls.name.text }
    if let ext = parent.as(ExtensionDeclSyntax.self), ext.extendedType.words.count == 1 {
      return ext.extendedType.words.first
    }
    return nil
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

// MARK: - IntermediateWriteFinder

private final class IntermediateWriteFinder: SyntaxVisitor {

  // MARK: Internal

  var writes = [FunctionCallExprSyntax]()

  override func visit(_ list: CodeBlockItemListSyntax) -> SyntaxVisitorContinueKind {
    for (previous, next) in zip(list, list.dropFirst()) {
      guard
        let write = next.item.as(FunctionCallExprSyntax.self),
        [["updateState"], ["self", ".", "updateState"], ["self", "?", ".", "updateState"]].contains(write.calledExpression.words),
        write.arguments.count == 2, write.arguments.last?.label?.text == "to"
      else { continue }
      if containsDirectAwait(previous) {
        writes.append(write)
      }
    }
    return .visitChildren
  }

  override func visit(_: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  override func visit(_: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  override func visit(_: MemberBlockSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  // MARK: Private

  private func containsDirectAwait(_ statement: CodeBlockItemSyntax) -> Bool {
    var result = statement.item.as(ExprSyntax.self)
    if let local = statement.item.as(VariableDeclSyntax.self), local.bindings.count == 1 {
      result = local.bindings.first?.initializer?.value
    } else if
      let assignment = statement.item.as(SequenceExprSyntax.self),
      assignment.elements.count == 3,
      assignment.elements.dropFirst().first?.is(AssignmentExprSyntax.self) == true
    {
      result = assignment.elements.last
    }
    if let attempt = result?.as(TryExprSyntax.self) { result = attempt.expression }
    return result?.is(AwaitExprSyntax.self) == true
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
      closureDepth == 0,
      queuedStateArgument == nil,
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
    guard closureDepth == 0 else { return .visitChildren }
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
    closureDepth += 1
    return .visitChildren
  }

  override func visitPost(_: ClosureExprSyntax) {
    closureDepth -= 1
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

  private var closureDepth = 0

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
