// Created by avdn-dev.

import SwiftSyntax

extension UsageVisitor {

  // MARK: Internal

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
        "temporary-effect-owner",
        "Retain this effect owner before submitting work. Releasing it requests cancellation.",
      )
    }

    let operation = call.arguments.first(where: { $0.label?.text == "operation" })?.expression.as(ClosureExprSyntax.self) ??
      call.trailingClosure
    let receive = call.arguments.first(where: { $0.label?.text == "receive" })?.expression.as(ClosureExprSyntax.self) ??
      call.additionalTrailingClosures.first(where: { $0.label.text == "receive" })?.closure
    let includesOwner = call.arguments.contains { $0.label?.text == "for" && $0.expression.words == ["self"] }
    for closure in [operation, receive].compactMap({ $0 }) {
      let visitor = EffectBody(viewMode: .sourceAccurate)
      visitor.walk(closure.statements)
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
    }
  }

  // MARK: Private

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
  var selfUse: Syntax?
  var waits = [MemberAccessExprSyntax]()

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
}
