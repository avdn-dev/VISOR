// Created by avdn-dev.

import SwiftSyntax

func checkGuidance(in tree: SourceFileSyntax, report: @escaping (Syntax, String, String) -> Void) {
  let names = GuidanceNames(viewMode: .sourceAccurate)
  names.walk(tree)
  guard names.importsVISOR else { return }
  GuidanceVisitor(names: names, report: report).walk(tree)
}

// MARK: - GuidanceNames

/// Ignore an unqualified API name if the file declares its own meaning for it.
/// This deliberately favours a missed finding over one on another API.
private final class GuidanceNames: SyntaxVisitor {

  // MARK: Internal

  var importsVISOR = false

  func matches(_ spelling: String, _ name: String) -> Bool {
    guard let module = Self.modules[name] else { return false }
    return spelling == "\(module).\(name)" || (spelling == name && !shadowed.contains(name))
  }

  override func visit(_ node: ImportDeclSyntax) -> SyntaxVisitorContinueKind {
    let module = node.path.first?.name.text
    if module == "VISOR" { importsVISOR = true }
    if
      node.importKindSpecifier != nil, let name = node.path.last?.name.text,
      let expectedModule = Self.modules[name], module != expectedModule
    {
      shadowed.insert(name)
    }
    return .skipChildren
  }

  override func visit(_ token: TokenSyntax) -> SyntaxVisitorContinueKind {
    guard
      case .identifier(let name) = token.tokenKind,
      Self.modules[name] != nil, let parent = token.parent
    else { return .skipChildren }
    if
      parent.asProtocol(NamedDeclSyntax.self)?.name == token ||
      parent.is(IdentifierPatternSyntax.self) ||
      parent.is(ClosureShorthandParameterSyntax.self) ||
      parent.is(GenericParameterSyntax.self) ||
      parent.as(FunctionParameterSyntax.self).map({ ($0.secondName ?? $0.firstName) == token }) == true ||
      parent.as(ClosureParameterSyntax.self).map({ ($0.secondName ?? $0.firstName) == token }) == true
    {
      shadowed.insert(name)
    }
    return .skipChildren
  }

  // MARK: Private

  private static let modules = [
    "Task": "_Concurrency",
    "withObservationTracking": "Observation",
    "ViewModel": "VISOR",
    "LazyViewModel": "VISOR",
    "ViewModelBindings": "VISOR",
  ]

  private var shadowed = Set<String>()

}

// MARK: - GuidanceVisitor

private final class GuidanceVisitor: SyntaxVisitor {

  // MARK: Lifecycle

  init(names: GuidanceNames, report: @escaping (Syntax, String, String) -> Void) {
    self.names = names
    self.report = report
    super.init(viewMode: .sourceAccurate)
  }

  // MARK: Internal

  override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
    guard hasMacro(node.attributes, "ViewModel") else { return .visitChildren }
    for member in node.memberBlock.members {
      if let function = member.decl.as(FunctionDeclSyntax.self), let body = function.body {
        let parameters = function.signature.parameterClause.parameters
        let isActionHandler = function.name.text == "handle" &&
          parameters.count == 1 && parameters.first?.firstName.text == "_" &&
          ["Action", "Self.Action", "\(node.name.text).Action"].contains(parameters.first?.type.trimmedDescription) &&
          ["ActionCompletion", "VISOR.ActionCompletion"].contains(function.signature.returnClause?.type.trimmedDescription) &&
          !function.modifiers.contains { ["static", "class"].contains($0.name.text) }
        check(body, in: .model(actionHandler: isActionHandler))
      } else if let body = member.decl.as(InitializerDeclSyntax.self)?.body {
        check(body, in: .model(actionHandler: false))
      }
    }
    return .visitChildren
  }

  override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
    guard hasMacro(node.attributes, "LazyViewModel") else { return .visitChildren }
    for member in node.memberBlock.members {
      if
        let function = member.decl.as(FunctionDeclSyntax.self), function.name.text == "readyContent",
        let body = function.body
      {
        check(body, in: .lazyView)
      } else if let property = member.decl.as(VariableDeclSyntax.self) {
        for binding in property.bindings {
          guard
            let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text,
            ["body", "pendingContent", "failureContent"].contains(name),
            let accessors = binding.accessorBlock
          else { continue }
          check(accessors, in: .lazyView)
        }
      }
    }
    return .visitChildren
  }

  // MARK: Private

  private let names: GuidanceNames
  private let report: (Syntax, String, String) -> Void

  private func hasMacro(_ attributes: AttributeListSyntax, _ name: String) -> Bool {
    attributes.contains { element in
      guard let spelling = element.as(AttributeSyntax.self)?.attributeName.trimmedDescription else { return false }
      return names.matches(spelling, name)
    }
  }

  private func check(_ body: some SyntaxProtocol, in context: GuidanceContext) {
    GuidanceCalls(context: context, names: names, report: report).walk(body)
  }
}

// MARK: - GuidanceContext

private enum GuidanceContext {
  case model(actionHandler: Bool)
  case lazyView
}

// MARK: - GuidanceCalls

private final class GuidanceCalls: SyntaxVisitor {

  // MARK: Lifecycle

  init(context: GuidanceContext, names: GuidanceNames, report: @escaping (Syntax, String, String) -> Void) {
    self.context = context
    self.names = names
    self.report = report
    super.init(viewMode: .sourceAccurate)
  }

  // MARK: Internal

  /// A local declaration has its own responsibility. SwiftUI result-builder
  /// closures, however, can contain the control that receives a binding.
  override func visit(_: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  override func visit(_: MemberBlockSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  override func visit(_: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
    if case .lazyView = context { return .visitChildren }
    return .skipChildren
  }

  override func visit(_ call: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    var callee = call.calledExpression
    if
      let member = callee.as(MemberAccessExprSyntax.self), member.declName.baseName.text == "init",
      let base = member.base
    {
      callee = base
    }
    let spelling = qualifiedName(of: callee)
    switch context {
    case .model(let actionHandler):
      if actionHandler, isTaskCreation(call, callee: callee, spelling: spelling) {
        report(
          Syntax(call.calledExpression),
          "task-in-action-handler",
          "Submit asynchronous action work to a retained effect and return its completion.",
        )
      } else if
        names.matches(spelling, "withObservationTracking"),
        call.arguments.contains(where: { $0.label?.text == "onChange" }) ||
        call.additionalTrailingClosures.contains(where: { $0.label.text == "onChange" }) ||
        (call.arguments.count == 1 && call.trailingClosure != nil)
      {
        report(
          Syntax(call.calledExpression),
          "manual-model-observation",
          "Use a producer-owned observation source with @Bound or @Reaction in this ViewModel.",
        )
      }

    case .lazyView:
      if names.matches(spelling, "ViewModelBindings"), call.arguments.count == 1, call.arguments.first?.label == nil {
        report(
          Syntax(call.calledExpression),
          "unguarded-lazy-bindings",
          "Use the bindings supplied to readyContent so writes follow the current observation session.",
        )
      }
    }
    return .visitChildren
  }

  // MARK: Private

  private let context: GuidanceContext
  private let names: GuidanceNames
  private let report: (Syntax, String, String) -> Void

  private func isTaskCreation(_ call: FunctionCallExprSyntax, callee: ExprSyntax, spelling: String) -> Bool {
    guard call.trailingClosure != nil || call.arguments.contains(where: { $0.label?.text == "operation" })
    else { return false }
    if names.matches(spelling, "Task") { return true }
    guard
      let member = callee.as(MemberAccessExprSyntax.self),
      ["detached", "immediate", "immediateDetached"].contains(member.declName.baseName.text),
      let base = member.base
    else { return false }
    return names.matches(qualifiedName(of: base), "Task")
  }

  private func qualifiedName(of expression: ExprSyntax) -> String {
    if let generic = expression.as(GenericSpecializationExprSyntax.self) {
      return qualifiedName(of: generic.expression)
    }
    if let reference = expression.as(DeclReferenceExprSyntax.self) { return reference.baseName.text }
    if let member = expression.as(MemberAccessExprSyntax.self), let base = member.base {
      return "\(qualifiedName(of: base)).\(member.declName.baseName.text)"
    }
    return ""
  }
}
