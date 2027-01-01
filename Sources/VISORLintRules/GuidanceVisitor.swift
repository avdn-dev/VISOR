// Created by avdn-dev.

import SwiftSyntax

extension UsageVisitor {
  func checkModelGuidance(members: MemberBlockItemListSyntax, modelName: String) {
    for member in members {
      if let function = member.decl.as(FunctionDeclSyntax.self), let body = function.body {
        let parameters = function.signature.parameterClause.parameters
        let isActionHandler = function.name.text == "handle" &&
          parameters.count == 1 && parameters.first?.firstName.text == "_" &&
          ["Action", "Self.Action", "\(modelName).Action"].contains(parameters.first?.type.trimmedDescription) &&
          ["ActionCompletion", "VISOR.ActionCompletion"].contains(function.signature.returnClause?.type.trimmedDescription) &&
          !function.modifiers.contains { ["static", "class"].contains($0.name.text) }
        let isReaction = function.attributes.contains { element in
          guard let attribute = element.as(AttributeSyntax.self) else { return false }
          return types.matches(attribute.attributeName.words, at: attribute, module: "VISOR", name: "Reaction")
        }
        GuidanceVisitor(usage: self, actionHandler: isActionHandler, reaction: isReaction).walk(body)
      } else if let body = member.decl.as(InitializerDeclSyntax.self)?.body {
        GuidanceVisitor(usage: self, actionHandler: false, reaction: false).walk(body)
      }
    }
  }
}

// MARK: - GuidanceVisitor

private final class GuidanceVisitor: SyntaxVisitor {

  // MARK: Lifecycle

  init(usage: UsageVisitor, actionHandler: Bool, reaction: Bool) {
    self.usage = usage
    self.actionHandler = actionHandler
    self.reaction = reaction
    super.init(viewMode: .sourceAccurate)
  }

  // MARK: Internal

  override func visit(_: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  override func visit(_: MemberBlockSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  override func visit(_: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
    closureDepth += 1
    return .visitChildren
  }

  override func visitPost(_: ClosureExprSyntax) {
    closureDepth -= 1
  }

  override func visit(_ call: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    if actionHandler, closureDepth == 0, isTaskCreation(call) {
      usage.emit(
        Syntax(call.calledExpression),
        .taskInActionHandler,
        "Submit asynchronous action work to a retained effect and return its completion.",
      )
    } else if reaction, closureDepth == 0, isTaskCreation(call) {
      usage.emit(
        Syntax(call.calledExpression),
        .taskInReaction,
        "Make this @Reaction method async or submit work to a retained effect owner instead of starting an unstructured Task.",
      )
    } else if
      matches(call.calledExpression, module: "Observation", name: "withObservationTracking"),
      call.arguments.contains(where: { $0.label?.text == "onChange" }) ||
      call.additionalTrailingClosures.contains(where: { $0.label.text == "onChange" }) ||
      (call.arguments.count == 1 && call.trailingClosure != nil)
    {
      usage.emit(
        Syntax(call.calledExpression),
        .manualModelObservation,
        "Consider a producer-owned observation source with @Bound or @Reaction for model state.",
      )
    }
    return .visitChildren
  }

  // MARK: Private

  private let usage: UsageVisitor
  private let actionHandler: Bool
  private let reaction: Bool
  private var closureDepth = 0

  private func isTaskCreation(_ call: FunctionCallExprSyntax) -> Bool {
    guard call.trailingClosure != nil || call.arguments.contains(where: { $0.label?.text == "operation" })
    else { return false }
    var callee = call.calledExpression
    if
      let member = callee.as(MemberAccessExprSyntax.self),
      ["init", "detached", "immediate", "immediateDetached"].contains(member.declName.baseName.text),
      let base = member.base
    {
      callee = base
    }
    if let generic = callee.as(GenericSpecializationExprSyntax.self) { callee = generic.expression }
    return matches(callee, module: "_Concurrency", name: "Task")
  }

  /// These APIs can be available without an explicit import in this file.
  private func matches(_ expression: ExprSyntax, module: String, name: String) -> Bool {
    let path = memberPath(expression)
    return path == [module, name] || (path == [name] && !usage.types.isUnqualifiedSymbolShadowed(name, at: expression))
  }
}
