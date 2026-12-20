// Created by avdn-dev.

import SwiftSyntax

func checkObservationTests(
  in tree: SourceFileSyntax,
  types: ImportedTypes,
  includeIdioms: Bool,
  report: @escaping (Syntax, String, String) -> Void,
  warn: @escaping (Syntax, String, String) -> Void,
) {
  ObservationTestVisitor(
    types: types,
    includeIdioms: includeIdioms,
    report: report,
    warn: warn,
  ).walk(tree)
}

// MARK: - ObservationTestVisitor

private final class ObservationTestVisitor: SyntaxVisitor {

  // MARK: Lifecycle

  init(
    types: ImportedTypes,
    includeIdioms: Bool,
    report: @escaping (Syntax, String, String) -> Void,
    warn: @escaping (Syntax, String, String) -> Void,
  ) {
    self.types = types
    self.includeIdioms = includeIdioms
    self.report = report
    self.warn = warn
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
      report(Syntax(value), "invalid-history-capacity", "Supply a positive maximumCommitCountPerAction.")
    }
    guard
      let scope = call.trailingClosure, scope.signature?.capture == nil,
      case .simpleInput(let parameters) = scope.signature?.parameterClause, parameters.count == 1,
      let handle = parameters.first?.name.text, handle != "_"
    else { return .visitChildren }
    let model = argument.as(DeclReferenceExprSyntax.self)?.baseName.text
    checkStatements(scope, handle: handle, model: model == handle ? nil : model, insidePerform: false)
    return .visitChildren
  }

  // MARK: Private

  private let types: ImportedTypes
  private let includeIdioms: Bool
  private let report: (Syntax, String, String) -> Void
  private let warn: (Syntax, String, String) -> Void

  private func observedArgument(_ call: FunctionCallExprSyntax) -> ExprSyntax? {
    guard
      types.matches(call.calledExpression.words, module: "VISORTesting", name: "observe"),
      let first = call.arguments.first, first.label == nil,
      call.arguments.dropFirst().allSatisfy({ ["maximumCommitCountPerAction", "sourceLocation"].contains($0.label?.text) })
    else { return nil }
    return first.expression
  }

  /// Inspect direct statements only. A helper or a conditional can perform
  /// through the handle, so any unrecognised use ends the ordering proof.
  private func checkStatements(_ scope: ClosureExprSyntax, handle: String, model: String?, insidePerform: Bool) {
    var beforeFirstPerform = true
    for statement in scope.statements {
      if let loop = statement.item.as(ForStmtSyntax.self) { checkPolling(loop) }
      let mutation = TestScopeMutation(model: model ?? handle, handle: handle)
      mutation.walk(statement.item)
      if mutation.found { break }

      guard let call = directCall(statement) else {
        if statement.item.words.contains(handle) { beforeFirstPerform = false }
        continue
      }
      let path = memberPath(call.calledExpression)
      if path == [handle, "expect"] {
        if insidePerform || beforeFirstPerform {
          report(
            Syntax(call),
            "expect-before-perform-completes",
            insidePerform
              ? "Move this history check outside the active perform closure."
              : "Complete a perform call before checking the recorded history.",
          )
        }
        checkExactChanges(call)
      } else if path == [handle, "perform"] {
        beforeFirstPerform = false
        if insidePerform {
          report(Syntax(call), "nested-perform", "Finish the current perform before opening another on this test handle.")
        } else if
          let operation = call.trailingClosure ?? call.arguments.first?.expression.as(ClosureExprSyntax.self),
          operation.signature == nil
        {
          checkStatements(operation, handle: handle, model: model, insidePerform: true)
          if includeIdioms, let model {
            checkActionCompletion(in: operation, model: model, warn: warn)
          }
        }
      } else {
        if statement.item.words.contains(handle) { beforeFirstPerform = false }
        if
          let model, let nested = observedArgument(call), memberPath(nested) == [model],
          let definition = binding(of: nested), definition.accessorBlock == nil,
          definition.nearest(VariableDeclSyntax.self)?.bindingSpecifier.text == "let"
        {
          report(
            Syntax(call),
            "nested-observation-of-same-model",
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

  private func checkExactChanges(_ call: FunctionCallExprSyntax) {
    guard
      let argument = call.arguments.first(where: { $0.label?.text == "hasExactChanges" }),
      let array = argument.expression.as(ArrayExprSyntax.self)
    else { return }
    var previous: String?
    for element in array.elements {
      let value = element.expression
      // A member reference can be a computed property. Interpolations can also
      // produce a different value on each evaluation.
      guard
        value.is(BooleanLiteralExprSyntax.self) || value.is(IntegerLiteralExprSyntax.self) ||
        value.is(NilLiteralExprSyntax.self) ||
        value.as(StringLiteralExprSyntax.self)?.segments.allSatisfy({ $0.is(StringSegmentSyntax.self) }) == true
      else {
        previous = nil
        continue
      }
      let literal = value.trimmedDescription
      if literal == previous {
        report(Syntax(value), "duplicate-exact-change", "Adjacent equal values collapse into one recorded change.")
      }
      previous = literal
    }
  }

  private func checkPolling(_ loop: ForStmtSyntax) {
    guard
      !types.declaredTypes.contains("Task"),
      loop.pattern.is(WildcardPatternSyntax.self), loop.whereClause == nil,
      let range = loop.sequence.as(SequenceExprSyntax.self),
      range.elements.count == 3, range.elements.first?.is(IntegerLiteralExprSyntax.self) == true,
      ["..<", "..."].contains(range.elements.dropFirst().first?.trimmedDescription),
      range.elements.last?.is(IntegerLiteralExprSyntax.self) == true,
      loop.body.statements.count == 1,
      loop.body.statements.first?.item.words == ["await", "Task", ".", "yield", "(", ")"]
    else { return }
    warn(Syntax(loop), "polling-in-observation-test", "Wait for an event or action completion instead of counting yields.")
  }

  private func checkSnapshotWait(_ call: FunctionCallExprSyntax, member: MemberAccessExprSyntax) {
    guard
      let base = member.base,
      let type = binding(of: base)?.typeAnnotation?.type,
      types.matches(Array(type.words.prefix { $0 != "<" }), module: "VISORObservation", name: "ObservationSource"),
      let test = call.nearest(FunctionDeclSyntax.self),
      test.attributes.contains(where: { element in
        guard let attribute = element.as(AttributeSyntax.self) else { return false }
        return types.matches(attribute.attributeName.words, module: "Testing", name: "Test")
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
    warn(
      Syntax(member.declName),
      "unbounded-snapshot-wait",
      "Consider a timeLimit on this test or suite. ObservationSource.waitUntil has no deadline.",
    )
  }
}
