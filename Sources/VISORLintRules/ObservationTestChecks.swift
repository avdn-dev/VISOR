// Created by avdn-dev.

import SwiftSyntax

func checkObservationTests(
  in tree: SourceFileSyntax,
  types: ImportedTypes,
  includeIdioms: Bool,
  emit: @escaping (Syntax, LintRule, String) -> Void,
) {
  ObservationTestVisitor(
    types: types,
    includeIdioms: includeIdioms,
    emit: emit,
  ).walk(tree)
}

// MARK: - ObservationTestVisitor

private final class ObservationTestVisitor: SyntaxVisitor {

  // MARK: Lifecycle

  init(
    types: ImportedTypes,
    includeIdioms: Bool,
    emit: @escaping (Syntax, LintRule, String) -> Void,
  ) {
    self.types = types
    self.includeIdioms = includeIdioms
    self.emit = emit
    super.init(viewMode: .sourceAccurate)
  }

  // MARK: Internal

  override func visit(_ call: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    if let member = call.calledExpression.as(MemberAccessExprSyntax.self), member.declName.baseName.text == "waitUntil" {
      checkSnapshotWait(call, member: member)
    }
    guard let argument = observedArgument(call) else { return .visitChildren }
    if
      let value = call.arguments.first(where: { $0.label?.text == "maximumCommitCountPerAction" })?.expression,
      isNonpositiveIntegerLiteral(value)
    {
      emit(Syntax(value), .invalidHistoryCapacity, "Supply a positive maximumCommitCountPerAction.")
    }
    guard
      let scope = call.trailingClosure, scope.signature?.capture == nil,
      let rawHandle = singleParameterName(in: scope.signature?.parameterClause)
    else { return .visitChildren }
    let handle = rawHandle == "_" ? nil : rawHandle
    let model = memberPath(argument)
    let effectiveModel = handle.map { model?.first == $0 ? nil : model } ?? model
    if let handle {
      ExactChangeVisitor(handle: handle, scope: scope, emit: emit).walk(scope.statements)
    }
    ObservationScopeVisitor(types: types, model: effectiveModel, scope: scope, emit: emit).walk(scope.statements)
    checkStatements(scope, handle: handle, model: effectiveModel, insidePerform: false)
    return .visitChildren
  }

  // MARK: Private

  private let types: ImportedTypes
  private let includeIdioms: Bool
  private let emit: (Syntax, LintRule, String) -> Void

  private func singleParameterName(in clause: ClosureSignatureSyntax.ParameterClause?) -> String? {
    guard let clause else { return nil }
    switch clause {
    case .simpleInput(let parameters):
      guard parameters.count == 1 else { return nil }
      return parameters.first?.name.text

    case .parameterClause(let parameters):
      guard parameters.parameters.count == 1, let parameter = parameters.parameters.first else { return nil }
      return (parameter.secondName ?? parameter.firstName).text

    @unknown default:
      return nil
    }
  }

  private func observedArgument(_ call: FunctionCallExprSyntax) -> ExprSyntax? {
    observedTarget(in: call, types: types)
  }

  /// Inspect direct statements only. A helper or a conditional can perform
  /// through the handle, so any unrecognised use ends the ordering proof.
  private func checkStatements(_ scope: ClosureExprSyntax, handle: String?, model: [String]?, insidePerform: Bool) {
    var beforeFirstPerform = true
    for statement in scope.statements {
      if let loop = statement.item.as(ForStmtSyntax.self) { checkPolling(loop) }
      if let loop = statement.item.as(WhileStmtSyntax.self) { checkWhilePolling(loop) }
      let mutation = TestScopeMutation(model: model, handle: handle)
      mutation.walk(statement.item)
      if mutation.found { break }

      guard let call = directCall(statement) else {
        if let handle, statement.item.words.contains(handle) { beforeFirstPerform = false }
        continue
      }
      let path = memberPath(call.calledExpression)
      if let handle, path == [handle, "expect"] {
        if insidePerform || beforeFirstPerform {
          emit(
            Syntax(call),
            .expectBeforePerformCompletes,
            insidePerform
              ? "Move this history check outside the active perform closure."
              : "Complete a perform call before checking the recorded history.",
          )
        }
      } else if let handle, path == [handle, "perform"] {
        beforeFirstPerform = false
        if insidePerform {
          emit(Syntax(call), .nestedPerform, "Finish the current perform before opening another on this test handle.")
        } else if
          let operation = call.trailingClosure ?? call.arguments.first?.expression.as(ClosureExprSyntax.self),
          operation.signature == nil
        {
          checkStatements(operation, handle: handle, model: model, insidePerform: true)
          if includeIdioms, let model {
            let capturesResult = statement.item.is(VariableDeclSyntax.self)
            checkActionCompletion(in: operation, model: model, capturesResult: capturesResult, emit: emit)
          }
        }
      } else {
        if let handle, statement.item.words.contains(handle) { beforeFirstPerform = false }
        if
          let model, let nested = observedArgument(call), memberPath(nested) == model,
          isImmutableBinding(nested)
        {
          emit(
            Syntax(call),
            .nestedObservationOfSameModel,
            "End the existing observation before observing this model again.",
          )
        }
      }
    }
  }

  private func directCall(_ statement: CodeBlockItemSyntax) -> FunctionCallExprSyntax? {
    var value = statement.item.as(ExprSyntax.self)
    if let variable = statement.item.as(VariableDeclSyntax.self), variable.bindings.count == 1 {
      value = variable.bindings.first?.initializer?.value
    }
    if let attempt = value?.as(TryExprSyntax.self) { value = attempt.expression }
    if let awaited = value?.as(AwaitExprSyntax.self) { value = awaited.expression }
    return value?.as(FunctionCallExprSyntax.self)
  }

  private func checkPolling(_ loop: ForStmtSyntax) {
    guard
      !types.isUnqualifiedSymbolShadowed("Task", at: loop),
      loop.pattern.is(WildcardPatternSyntax.self), loop.whereClause == nil,
      let range = loop.sequence.as(SequenceExprSyntax.self),
      range.elements.count == 3, range.elements.first?.is(IntegerLiteralExprSyntax.self) == true,
      ["..<", "..."].contains(range.elements.dropFirst().first?.trimmedDescription),
      range.elements.last?.is(IntegerLiteralExprSyntax.self) == true,
      loop.body.statements.count == 1,
      loop.body.statements.first?.item.words == ["await", "Task", ".", "yield", "(", ")"]
    else { return }
    emit(Syntax(loop), .pollingInObservationTest, "Wait for an event or action completion instead of counting yields.")
  }

  private func checkWhilePolling(_ loop: WhileStmtSyntax) {
    guard
      !types.isUnqualifiedSymbolShadowed("Task", at: loop),
      loop.body.statements.count == 1,
      loop.body.statements.first?.item.words == ["await", "Task", ".", "yield", "(", ")"]
    else { return }
    emit(Syntax(loop), .pollingInObservationTest, "Wait for an event or action completion instead of polling with Task.yield().")
  }

  private func checkSnapshotWait(_ call: FunctionCallExprSyntax, member: MemberAccessExprSyntax) {
    guard
      let base = member.base,
      isObservationSourceExpression(base, types: types),
      let test = call.nearest(FunctionDeclSyntax.self),
      test.attributes.contains(where: { element in
        guard let attribute = element.as(AttributeSyntax.self) else { return false }
        return types.matches(attribute.attributeName.words, at: attribute, module: "Testing", name: "Test")
      })
    else { return }
    var owner: Syntax? = Syntax(test)
    while let node = owner {
      if node.is(ExtensionDeclSyntax.self) { return }
      if let declaration = node.asProtocol(WithAttributesSyntax.self), declaration.attributes.words.contains("timeLimit") {
        return
      }
      owner = node.parent
    }
    emit(
      Syntax(member.declName),
      .unboundedSnapshotWait,
      "Consider a timeLimit on this test or suite. ObservationSource.waitUntil has no deadline.",
    )
  }
}

// MARK: - ExactChangeVisitor

private final class ExactChangeVisitor: SyntaxVisitor {

  // MARK: Lifecycle

  init(handle: String, scope: ClosureExprSyntax, emit: @escaping (Syntax, LintRule, String) -> Void) {
    self.handle = handle
    scopeID = scope.id
    self.emit = emit
    super.init(viewMode: .sourceAccurate)
  }

  // MARK: Internal

  override func visit(_ call: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    guard
      memberPath(call.calledExpression) == [handle, "expect"],
      !isHandleShadowed(at: call),
      let argument = call.arguments.first(where: { $0.label?.text == "hasExactChanges" }),
      let array = argument.expression.as(ArrayExprSyntax.self)
    else { return .visitChildren }
    var previous: String?
    for element in array.elements {
      let value = element.expression
      guard let literal = comparableLiteral(value) else {
        previous = nil
        continue
      }
      if literal == previous {
        emit(Syntax(value), .duplicateExactChange, "Adjacent equal values collapse into one recorded change.")
      }
      previous = literal
    }
    return .visitChildren
  }

  // MARK: Private

  private let handle: String
  private let scopeID: SyntaxIdentifier
  private let emit: (Syntax, LintRule, String) -> Void

  private func comparableLiteral(_ expression: ExprSyntax) -> String? {
    let value = unwrapParentheses(expression)
    if
      value.is(BooleanLiteralExprSyntax.self) ||
      value.is(IntegerLiteralExprSyntax.self) ||
      value.is(FloatLiteralExprSyntax.self) ||
      value.is(NilLiteralExprSyntax.self)
    {
      return value.trimmedDescription
    }
    if
      let string = value.as(StringLiteralExprSyntax.self),
      string.segments.allSatisfy({ $0.is(StringSegmentSyntax.self) })
    {
      return value.trimmedDescription
    }
    if
      let prefix = value.as(PrefixOperatorExprSyntax.self),
      prefix.operator.text == "-",
      let operand = unwrapParentheses(prefix.expression) as ExprSyntax?,
      operand.is(IntegerLiteralExprSyntax.self) || operand.is(FloatLiteralExprSyntax.self)
    {
      return "-\(operand.trimmedDescription)"
    }
    return nil
  }

  private func isHandleShadowed(at node: some SyntaxProtocol) -> Bool {
    isShadowedInScope(handle, at: node, stoppingAt: scopeID, ignoreShorthandCaptures: true)
  }
}

private func observedTarget(in call: FunctionCallExprSyntax, types: ImportedTypes) -> ExprSyntax? {
  guard
    types.matches(call.calledExpression.words, at: call, module: "VISORTesting", name: "observe"),
    let first = call.arguments.first, first.label == nil,
    call.arguments.dropFirst().allSatisfy({ ["maximumCommitCountPerAction", "sourceLocation"].contains($0.label?.text) })
  else { return nil }
  return first.expression
}

// MARK: - ObservationScopeVisitor

/// Checks `Task.sleep` and unawaited `model.handle(...)` anywhere inside an
/// `observe` scope while ignoring closures passed as dependency arguments.
private final class ObservationScopeVisitor: SyntaxVisitor {

  // MARK: Lifecycle

  init(
    types: ImportedTypes,
    model: [String]?,
    scope: ClosureExprSyntax,
    emit: @escaping (Syntax, LintRule, String) -> Void,
  ) {
    self.types = types
    self.model = model
    scopeID = scope.id
    self.emit = emit
    super.init(viewMode: .sourceAccurate)
  }

  // MARK: Internal

  override func visit(_ closure: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
    // Nested `observe(...)` scopes are walked by ObservationTestVisitor with their own scope visitor.
    if
      let parentCall = closure.parent?.as(FunctionCallExprSyntax.self),
      parentCall.trailingClosure?.id == closure.id,
      observedTarget(in: parentCall, types: types) != nil
    {
      return .skipChildren
    }
    // Allow `perform { ... }` trailing closures and `Task { ... }` blocks,
    // but skip closures passed as dependency-injection arguments (e.g. `sleep: { try await Task.sleep(for: $0) }`).
    if
      let labelled = closure.parent?.as(LabeledExprSyntax.self),
      let label = labelled.label?.text,
      label != "operation"
    {
      return .skipChildren
    }
    return .visitChildren
  }

  override func visit(_: MemberBlockSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  override func visit(_ call: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    if
      let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.text == "sleep",
      let base = member.base,
      let basePath = memberPath(base),
      basePath == ["_Concurrency", "Task"] || (basePath == ["Task"] && !types.isUnqualifiedSymbolShadowed("Task", at: call))
    {
      emit(
        Syntax(call.calledExpression),
        .sleepInObservationTest,
        "Replace Task.sleep in an observation test with an event, action completion, or injected clock.",
      )
    }
    return .visitChildren
  }

  override func visit(_ awaited: AwaitExprSyntax) -> SyntaxVisitorContinueKind {
    guard
      let model,
      !isModelShadowed(at: awaited),
      let call = awaited.expression.as(FunctionCallExprSyntax.self),
      call.arguments.count == 1,
      call.arguments.first?.label == nil,
      call.trailingClosure == nil,
      memberPath(call.calledExpression) == model + ["handle"],
      unawaitedActionHandleMessage(for: awaited, types: types) == nil
    else { return .visitChildren }

    emit(
      Syntax(awaited),
      .unawaitedActionHandle,
      "handle(_:) returns ActionCompletion synchronously. Call await ...handle(...).wait() to wait for completion.",
    )
    return .visitChildren
  }

  // MARK: Private

  private let types: ImportedTypes
  private let model: [String]?
  private let scopeID: SyntaxIdentifier
  private let emit: (Syntax, LintRule, String) -> Void

  private func isModelShadowed(at node: some SyntaxProtocol) -> Bool {
    guard let rootName = model?.first else { return false }
    return isShadowedInScope(rootName, at: node, stoppingAt: scopeID, ignoreShorthandCaptures: true)
  }
}
