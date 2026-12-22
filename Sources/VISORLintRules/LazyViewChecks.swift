// Created by avdn-dev.

import SwiftSyntax

extension UsageVisitor {

  // MARK: Internal

  func checkLazyView(_ view: StructDeclSyntax) {
    guard
      view.attributes.contains(where: { element in
        guard let attribute = element.as(AttributeSyntax.self) else { return false }
        return types.matches(attribute.attributeName.words, module: "VISOR", name: "LazyViewModel")
      })
    else { return }

    let hasReadyMethod = view.memberBlock.members.contains { $0.decl.as(FunctionDeclSyntax.self)?.name.text == "readyContent" }
    for member in view.memberBlock.members {
      if let method = member.decl.as(FunctionDeclSyntax.self), method.name.text == "readyContent" {
        checkReadyInputs(method)
      }
      if let property = member.decl.as(VariableDeclSyntax.self) {
        for binding in property.bindings {
          switch binding.pattern.words {
          case ["body"]:
            checkMount(binding)
            if !hasReadyMethod { checkInlinePendingContent(binding) }

          case ["pendingContent"]:
            checkPendingContent(binding)

          default:
            break
          }
        }
      }
    }
  }

  // MARK: Private

  /// Only inspect a complete, single-expression body. A helper property or
  /// method could mount content on the view's behalf.
  private func checkMount(_ binding: PatternBindingSyntax) {
    guard let expression = returnedExpression(binding) else { return }
    if isPlaceholder(expression) {
      report(
        Syntax(expression),
        "unmounted-lazy-content",
        "Mount content in body so the lazy model can start, or remove @LazyViewModel from this placeholder.",
      )
      return
    }
    guard
      let branch = expression.as(IfExprSyntax.self), branch.conditions.count == 1,
      let condition = branch.conditions.first,
      isReadinessCheck(condition),
      let mounted = singleExpression(branch.body.statements),
      mounted.words.starts(with: ["content"]) || mounted.words.starts(with: ["self", ".", "content"])
    else { return }
    if let alternative = branch.elseBody {
      guard
        case .codeBlock(let block) = alternative,
        let fallback = singleExpression(block.statements), isPlaceholder(fallback)
      else { return }
    }
    report(
      Syntax(condition),
      "readiness-deadlock",
      "Mount content before checking state. The lazy model cannot become ready until content appears.",
    )
  }

  private func isReadinessCheck(_ condition: ConditionElementSyntax) -> Bool {
    if case .optionalBinding(let binding) = condition.condition {
      guard binding.pattern.words != ["content"] else { return false }
      guard let value = binding.initializer?.value else { return binding.pattern.words == ["state"] }
      return memberPath(value) == ["state"] || memberPath(value) == ["self", "state"]
    }
    return [["state", "!=", "nil"], ["nil", "!=", "state"], ["self", ".", "state", "!=", "nil"]]
      .contains(condition.words)
  }

  private func isPlaceholder(_ expression: ExprSyntax) -> Bool {
    if
      (memberPath(expression) == ["Color", "clear"] && !types.declaredTypes.contains("Color")) ||
      memberPath(expression) == ["SwiftUI", "Color", "clear"]
    {
      return true
    }
    guard
      let call = expression.as(FunctionCallExprSyntax.self),
      let path = memberPath(call.calledExpression), let name = path.last,
      (path == [name] && !types.declaredTypes.contains(name)) || path == ["SwiftUI", name],
      ["Text", "EmptyView", "ProgressView", "Spacer"].contains(name),
      call.trailingClosure == nil
    else { return false }
    return call.arguments.allSatisfy { $0.expression.is(StringLiteralExprSyntax.self) }
  }

  private func checkReadyInputs(_ method: FunctionDeclSyntax) {
    guard let body = method.body else { return }
    let parameters = method.signature.parameterClause.parameters
    let usage = ReadyInputUsage(viewMode: .sourceAccurate)
    usage.includeIdioms = includeIdioms
    usage.walk(body)
    func localName(_ label: String) -> String? {
      guard let parameter = parameters.first(where: { $0.firstName.text == label }) else { return nil }
      let name = (parameter.secondName ?? parameter.firstName).text
      return name == "_" || usage.shadowed.contains(name) ? nil : name
    }

    let model = localName("viewModel")
    let state = localName("state")
    if let hosted = parameters.first(where: { $0.firstName.text == "viewModel" }) {
      checkHostedBindings(usage, hosted: hosted)
    }
    for call in usage.bindings {
      guard
        types.matches(call.calledExpression.words, module: "SwiftUI", name: "Binding"),
        let get = call.arguments.first(where: { $0.label?.text == "get" })?.expression.as(ClosureExprSyntax.self),
        let read = memberPath(singleExpression(get.statements)), read.count >= 2,
        (read.count == 2 && read.first == state) || (read.count == 3 && read.first == model && read[1] == "state"),
        let setter = call.arguments.first(where: { $0.label?.text == "set" })?.expression.as(ClosureExprSyntax.self),
        let input = forwardedInput(setter),
        let action = dispatchArgument(setter, model: model, usage: usage)?.as(FunctionCallExprSyntax.self),
        let member = action.calledExpression.as(MemberAccessExprSyntax.self), member.base == nil,
        action.arguments.count == 1, action.arguments.first?.expression.words == [input]
      else { continue }
      warn(
        Syntax(call.calledExpression),
        "prefer-state-binding",
        "Consider @StateBinding for this action and use the bindings parameter of readyContent.",
      )
    }

    guard includeIdioms else { return }
    for parameter in parameters {
      let label = parameter.firstName.text
      guard let name = localName(label), !usage.used.contains(name), !usage.used.contains("$" + name) else { continue }
      // The macro requires at least one of state and viewModel. If neither
      // is used, retain state so the suggested edits remain valid together.
      guard
        label == "bindings" || (label == "viewModel" && state != nil) ||
        (label == "state" && model.map(usage.used.contains) == true)
      else { continue }
      warn(
        Syntax(parameter.firstName),
        "unused-ready-content-parameter",
        "Omit the unused \(label) parameter from readyContent.",
      )
    }
    for argument in usage.actionInputs {
      guard
        let closure = argument.expression.as(ClosureExprSyntax.self),
        let input = forwardedInput(closure),
        dispatchArgument(closure, model: model, usage: usage)?.words == [input]
      else { continue }
      warn(
        Syntax(closure),
        "prefer-action-sender",
        "Consider accepting the generated action sender in the child view when actions should follow presentation readiness.",
      )
    }
  }

  /// Only the viewModel argument of readyContent identifies the hosted instance.
  /// A second model of the same type can have an independent observation lifetime.
  private func checkHostedBindings(_ usage: ReadyInputUsage, hosted: FunctionParameterSyntax) {
    let name = (hosted.secondName ?? hosted.firstName).text
    guard name != "_" else { return }
    func isHosted(_ value: ExprSyntax?) -> Bool {
      guard let value, memberPath(value) == [name] else { return false }
      return declaration(of: value)?.id == hosted.id
    }

    for access in usage.bindingAccesses where isHosted(access.base) {
      report(
        Syntax(access.declName),
        "unguarded-lazy-bindings",
        "Use the bindings parameter of readyContent to reject writes after this observation session ends.",
      )
    }
    for call in usage.constructions {
      guard isHosted(call.arguments.first?.expression) else { continue }
      var constructor = call.calledExpression
      if
        let member = constructor.as(MemberAccessExprSyntax.self), member.declName.baseName.text == "init",
        let base = member.base
      {
        constructor = base
      }
      if let generic = constructor.as(GenericSpecializationExprSyntax.self) { constructor = generic.expression }
      guard types.matches(constructor.words, module: "VISOR", name: "ViewModelBindings") else { continue }
      report(
        Syntax(call.calledExpression),
        "unguarded-lazy-bindings",
        "Use the bindings supplied to readyContent instead of constructing bindings for the hosted model.",
      )
    }
  }
}

// MARK: - ReadyInputUsage

private final class ReadyInputUsage: SyntaxVisitor {
  var includeIdioms = false
  var used = Set<String>()
  var shadowed = Set<String>()
  var bindingAccesses = [MemberAccessExprSyntax]()
  var constructions = [FunctionCallExprSyntax]()
  var actionInputs = [LabeledExprSyntax]()
  var bindings = [FunctionCallExprSyntax]()

  override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
    if includeIdioms, node.parent?.as(MemberAccessExprSyntax.self)?.declName.id != node.id {
      used.insert(node.baseName.text)
    }
    return .skipChildren
  }

  override func visit(_ node: IdentifierPatternSyntax) -> SyntaxVisitorContinueKind {
    // This also protects shorthand optional bindings such as "if let state".
    shadowed.insert(node.identifier.text)
    return .skipChildren
  }

  override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
    if let signature = node.signature {
      shadowed.formUnion(signature.parameterClause?.words ?? [])
      for capture in signature.capture?.items ?? [] {
        used.formUnion(capture.words)
        if capture.words.contains("=") {
          shadowed.formUnion(capture.words.prefix { $0 != "=" })
        }
      }
    }
    return .visitChildren
  }

  override func visit(_ node: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
    if node.declName.baseName.text == "bindings" { bindingAccesses.append(node) }
    return .visitChildren
  }

  override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    if node.arguments.first?.label?.text == "get" { bindings.append(node) }
    if node.arguments.count == 1, node.arguments.first?.label == nil { constructions.append(node) }
    guard includeIdioms else { return .visitChildren }
    for argument in node.arguments where ["onAction", "send", "dispatch"].contains(argument.label?.text) {
      actionInputs.append(argument)
    }
    return .visitChildren
  }

  override func visit(_: MemberBlockSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    // Local functions can capture outer parameters or declare their own.
    // Preserve possible captures without attributing calls on local values.
    if includeIdioms { used.formUnion(node.words) }
    return .skipChildren
  }
}

private func forwardedInput(_ closure: ClosureExprSyntax) -> String? {
  guard let signature = closure.signature else { return "$0" }
  guard
    signature.capture == nil, case .simpleInput(let parameters) = signature.parameterClause,
    parameters.count == 1, let name = parameters.first?.name.text, name != "_"
  else { return nil }
  return name
}

private func dispatchArgument(_ closure: ClosureExprSyntax, model: String?, usage: ReadyInputUsage) -> ExprSyntax? {
  guard
    let call = singleExpression(closure.statements)?.as(FunctionCallExprSyntax.self),
    call.arguments.count == 1, let argument = call.arguments.first, argument.label == nil,
    let path = memberPath(call.calledExpression)
  else { return nil }
  if path == ["self", "send"] || (path == ["send"] && !usage.shadowed.contains("send")) { return argument.expression }
  if let model, path == [model, "handle"] { return argument.expression }
  return nil
}
