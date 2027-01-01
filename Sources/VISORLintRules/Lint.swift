// Created by avdn-dev.

import SwiftParser
import SwiftSyntax

// MARK: - LintSeverity

public enum LintSeverity: String, Sendable, Encodable {
  case warning
  case error
}

// MARK: - LintFinding

public struct LintFinding: Sendable, Encodable, Equatable {
  public let severity: LintSeverity
  public let path: String
  public let line: Int
  public let column: Int
  public let rule: String
  public let message: String
}

// MARK: - LintConfiguration

public struct LintConfiguration: Sendable, Equatable {

  // MARK: Lifecycle

  public init(
    includeIdioms: Bool = false,
    enabledRules: Set<LintRule>? = nil,
    disabledRules: Set<LintRule> = [],
  ) {
    self.includeIdioms = includeIdioms
    self.enabledRules = enabledRules
    self.disabledRules = disabledRules
  }

  // MARK: Public

  public let includeIdioms: Bool
  public let enabledRules: Set<LintRule>?
  public let disabledRules: Set<LintRule>

  public func isEnabled(_ rule: LintRule) -> Bool {
    if disabledRules.contains(rule) { return false }
    if let enabledRules { return enabledRules.contains(rule) }
    return !rule.requiresIdioms || includeIdioms
  }

  // MARK: Internal

  var shouldRunIdiomVisitors: Bool {
    includeIdioms || (enabledRules?.contains(where: \.requiresIdioms) == true)
  }
}

public func lint(_ source: String, path: String = "input.swift", includeIdioms: Bool = false) -> [LintFinding] {
  lint(source, path: path, configuration: LintConfiguration(includeIdioms: includeIdioms))
}

public func lint(
  _ source: String,
  path: String = "input.swift",
  configuration: LintConfiguration,
) -> [LintFinding] {
  guard source.contains("VISOR") else { return [] }
  let tree = Parser.parse(source: source)
  let types = ImportedTypes(tree)
  guard !types.modules.isDisjoint(with: ["VISOR", "VISORObservation", "VISORTesting", "VISORTestDoubles"]) else {
    return []
  }
  let converter = SourceLocationConverter(fileName: path, tree: tree)
  let suppressions = InlineSuppressions(tree: tree, converter: converter, path: path)
  let runIdioms = configuration.shouldRunIdiomVisitors
  var findings = [LintFinding]()
  func emit(_ node: Syntax, _ rule: LintRule, _ message: String) {
    guard configuration.isEnabled(rule) else { return }
    let location = converter.location(for: node.positionAfterSkippingLeadingTrivia)
    let finding = LintFinding(
      severity: rule.defaultSeverity,
      path: path,
      line: location.line,
      column: location.column,
      rule: rule.id,
      message: message,
    )
    if !suppressions.suppresses(finding) {
      findings.append(finding)
    }
  }
  let visitor = UsageVisitor(types: types, includeIdioms: runIdioms, emit: emit)
  visitor.walk(tree)
  if types.modules.contains("VISORTesting") {
    checkObservationTests(
      in: tree,
      types: types,
      includeIdioms: runIdioms,
      emit: emit,
    )
  }
  if configuration.isEnabled(.invalidSuppression) {
    findings.append(contentsOf: suppressions.invalidFindings)
  }
  return findings.sorted { ($0.line, $0.column, $0.rule) < ($1.line, $1.column, $1.rule) }
}

// MARK: - UsageVisitor

final class UsageVisitor: SyntaxVisitor {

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

  let types: ImportedTypes
  let includeIdioms: Bool
  let emit: (Syntax, LintRule, String) -> Void

  override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
    checkLazyView(node)
    checkRouterInView(node)
    checkDirectRouterInLazyView(node)
    return .visitChildren
  }

  override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
    if isModel(node) {
      checkModelGuidance(members: node.memberBlock.members, modelName: node.name.text)
      if includeIdioms {
        checkModelInitialisation(node)
        checkHandleDiscardableResult(members: node.memberBlock.members, modelName: node.name.text)
      }
    }
    return .visitChildren
  }

  override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
    if
      node.extendedType.words.count == 1,
      let modelName = node.extendedType.words.first,
      types.models.contains(modelName)
    {
      checkModelGuidance(members: node.memberBlock.members, modelName: modelName)
      if includeIdioms {
        checkHandleDiscardableResult(members: node.memberBlock.members, modelName: modelName)
      }
    }
    return .visitChildren
  }

  override func visit(_ node: ForStmtSyntax) -> SyntaxVisitorContinueKind {
    checkSourceIteration(node)
    return .visitChildren
  }

  override func visit(_ node: PatternBindingSyntax) -> SyntaxVisitorContinueKind {
    guard let expression = returnedExpression(node) else { return .visitChildren }
    checkObservationSource(node, expression)
    checkModalIdentity(node, expression)
    return .visitChildren
  }

  override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    checkEffectCapacity(node)
    checkDeepLinkScheme(node)
    checkRouterContentClosures(node)
    checkRedundantTaskAroundDispatch(node)
    guard let member = node.calledExpression.as(MemberAccessExprSyntax.self) else { return .visitChildren }
    let method = member.declName.baseName.text
    if includeIdioms, method == "all" {
      checkRedundantActionCompletion(node, member: member)
    }
    guard let base = member.base else { return .visitChildren }
    if method == "makeViewModel", node.arguments.isEmpty, isRoutedFactory(base) {
      emit(Syntax(member.declName), .routedFactoryWithoutRouter, "Let the routed host supply the router to this factory.")
    }
    if method == "run" || method == "runWithContext" || method == "enqueue" {
      checkEffect(node, base: base, method: method)
    }
    return .visitChildren
  }

  override func visit(_ node: AwaitExprSyntax) -> SyntaxVisitorContinueKind {
    checkUnawaitedActionHandle(node)
    return .visitChildren
  }

  override func visit(_ node: SubscriptCallExprSyntax) -> SyntaxVisitorContinueKind {
    checkRawStateMutationInView(node)
    return .visitChildren
  }

  override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
    checkInternalBridgeReference(Syntax(node), name: node.baseName.text)
    return .skipChildren
  }

  override func visit(_ node: IdentifierTypeSyntax) -> SyntaxVisitorContinueKind {
    checkInternalBridgeReference(Syntax(node.name), name: node.name.text)
    return .visitChildren
  }

  override func visit(_ node: MemberTypeSyntax) -> SyntaxVisitorContinueKind {
    checkInternalBridgeReference(Syntax(node.name), name: node.name.text)
    return .visitChildren
  }

  override func visit(_ node: SequenceExprSyntax) -> SyntaxVisitorContinueKind {
    checkBindingRedispatch(node)
    if includeIdioms { checkTaskReplacement(node) }
    return .visitChildren
  }

  // MARK: Private

  private func checkRedundantActionCompletion(_ node: FunctionCallExprSyntax, member: MemberAccessExprSyntax) {
    guard
      node.arguments.count == 1, let argument = node.arguments.first, argument.label == nil,
      let array = argument.expression.as(ArrayExprSyntax.self), array.elements.count < 2
    else { return }
    let isActionCompletion =
      if let base = member.base {
        types.matches(base.words, at: node, module: "VISOR", name: "ActionCompletion")
      } else {
        hasActionCompletionContext(node)
      }
    guard isActionCompletion else { return }
    emit(
      Syntax(member.declName),
      .redundantActionCompletion,
      array.elements.isEmpty ? "Use ActionCompletion.completed for no work." : "Use the single completion directly.",
    )
  }

  private func hasActionCompletionContext(_ node: FunctionCallExprSyntax) -> Bool {
    guard types.modules.contains("VISOR") else { return false }
    if
      let returnStmt = node.parent?.as(ReturnStmtSyntax.self),
      let function = returnStmt.nearest(FunctionDeclSyntax.self),
      let returnType = function.signature.returnClause?.type
    {
      return types.matches(returnType.words, at: node, module: "VISOR", name: "ActionCompletion")
    }
    if
      let initialiser = node.parent?.as(InitializerClauseSyntax.self),
      let binding = initialiser.parent?.as(PatternBindingSyntax.self),
      let type = binding.typeAnnotation?.type
    {
      return types.matches(type.words, at: node, module: "VISOR", name: "ActionCompletion")
    }
    return false
  }

  private func checkObservationSource(_ node: PatternBindingSyntax, _ expression: ExprSyntax) {
    guard
      let type = node.typeAnnotation?.type,
      types.matches(Array(type.words.prefix { $0 != "<" }), at: node, module: "VISORObservation", name: "ObservationSource")
    else { return }
    if
      let call = expression.as(FunctionCallExprSyntax.self),
      let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.text == "constant"
    {
      if
        let base = member.base,
        !types.matches(Array(base.words.prefix { $0 != "<" }), at: call, module: "VISORObservation", name: "ObservationSource")
      { return }
    } else if
      let member = expression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.text == "source",
      let call = member.base?.as(FunctionCallExprSyntax.self),
      types.matches(
        constructorTypeWords(call),
        at: call,
        module: "VISORObservation",
        name: "ObservationChannel",
      )
    {
      // A fresh producer also returns a new source identity on each read.
    } else {
      return
    }
    emit(
      Syntax(expression),
      .unstableObservationSource,
      "Store the source or channel once so every read returns the same observation source.",
    )
  }

  private func checkModalIdentity(_ node: PatternBindingSyntax, _ expression: ExprSyntax) {
    let uuidCall: FunctionCallExprSyntax? =
      if let direct = expression.as(FunctionCallExprSyntax.self) {
        direct
      } else if
        let member = expression.as(MemberAccessExprSyntax.self),
        member.declName.baseName.text == "uuidString",
        let base = member.base?.as(FunctionCallExprSyntax.self)
      {
        base
      } else {
        nil
      }
    guard
      node.pattern.words == ["id"],
      let call = uuidCall,
      call.arguments.isEmpty,
      types.matches(
        constructorTypeWords(call),
        at: call,
        modules: ["Foundation", "SwiftUI"],
        qualifier: "Foundation",
        name: "UUID",
      ),
      let variable = node.nearest(VariableDeclSyntax.self), variable.parent?.is(MemberBlockItemSyntax.self) == true,
      !variable.modifiers.contains(where: { ["static", "class"].contains($0.name.text) }),
      let owner = node.nearest(MemberBlockSyntax.self)?.parent,
      isModalDestinationOwner(owner)
    else { return }
    emit(
      Syntax(call),
      .unstableModalIdentity,
      "Create the destination ID once. A new UUID on each read changes the presentation identity.",
    )
  }

  private func isModalDestinationOwner(_ owner: Syntax) -> Bool {
    let inherited = (owner.as(EnumDeclSyntax.self)?.inheritanceClause ??
      owner.as(StructDeclSyntax.self)?.inheritanceClause ??
      owner.as(ClassDeclSyntax.self)?.inheritanceClause ??
      owner.as(ExtensionDeclSyntax.self)?.inheritanceClause)?
      .inheritedTypes
    if
      let inherited,
      inherited.contains(where: { entry in
        ["SheetDestination", "FullScreenDestination", "PresentableDestination"].contains {
          types.matches(entry.type.words, at: entry, module: "VISOR", name: $0)
        }
      })
    {
      return true
    }
    let ownerName = owner.as(EnumDeclSyntax.self)?.name.text ??
      owner.as(StructDeclSyntax.self)?.name.text ??
      owner.as(ClassDeclSyntax.self)?.name.text ??
      (owner.as(ExtensionDeclSyntax.self).flatMap { $0.extendedType.words.count == 1 ? $0.extendedType.words.first : nil })
    guard let ownerName else { return false }
    return types.modalDestinations.contains(ownerName)
  }

  private func isRoutedFactory(_ base: ExprSyntax) -> Bool {
    guard types.modules.contains("VISOR") else { return false }
    let definition = binding(of: base)
    if let definition, definition.nearest(VariableDeclSyntax.self)?.bindingSpecifier.text != "let" { return false }
    guard
      let call = (definition?.initializer?.value ?? base).as(FunctionCallExprSyntax.self),
      let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.text == "routed"
    else { return false }
    let words = member.base?.words ?? definition?.typeAnnotation?.type.words ?? []
    if words.count == 3, words[1...] == [".", "Factory"], types.models.contains(words[0]) { return true }
    return words.contains("<") &&
      types.matches(Array(words.prefix { $0 != "<" }), at: base, module: "VISOR", name: "ViewModelFactory")
  }
}
