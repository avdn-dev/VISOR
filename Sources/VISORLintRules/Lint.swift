// Created by avdn-dev.

import SwiftParser
import SwiftSyntax

// MARK: - LintSeverity

public enum LintSeverity: String {
  case warning
  case error
}

// MARK: - LintFinding

public struct LintFinding {
  public let severity: LintSeverity
  public let path: String
  public let line: Int
  public let column: Int
  public let rule: String
  public let message: String
}

public func lint(_ source: String, path: String = "input.swift", includeIdioms: Bool = false) -> [LintFinding] {
  guard source.contains("VISOR") else { return [] }
  let tree = Parser.parse(source: source)
  let types = ImportedTypes(tree)
  guard !types.modules.isDisjoint(with: ["VISOR", "VISORObservation", "VISORTesting"]) else { return [] }
  let converter = SourceLocationConverter(fileName: path, tree: tree)
  var findings = [LintFinding]()
  func record(_ node: Syntax, _ rule: String, _ message: String, _ severity: LintSeverity) {
    let location = converter.location(for: node.positionAfterSkippingLeadingTrivia)
    findings.append(LintFinding(
      severity: severity,
      path: path,
      line: location.line,
      column: location.column,
      rule: rule,
      message: message,
    ))
  }
  let report: (Syntax, String, String) -> Void = { record($0, $1, $2, .error) }
  let warn: (Syntax, String, String) -> Void = { record($0, $1, $2, .warning) }
  let visitor = UsageVisitor(types: types, includeIdioms: includeIdioms, report: report, warn: warn)
  visitor.walk(tree)
  if types.modules.contains("VISORTesting") {
    checkObservationTests(
      in: tree,
      types: types,
      includeIdioms: includeIdioms,
      report: report,
      warn: warn,
    )
  }
  return findings.sorted { ($0.line, $0.column, $0.rule) < ($1.line, $1.column, $1.rule) }
}

// MARK: - UsageVisitor

final class UsageVisitor: SyntaxVisitor {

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

  let types: ImportedTypes
  let includeIdioms: Bool
  let report: (Syntax, String, String) -> Void
  let warn: (Syntax, String, String) -> Void

  override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
    checkLazyView(node)
    return .visitChildren
  }

  override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
    if isModel(node) {
      checkModelGuidance(node)
      if includeIdioms { checkModelInitialisation(node) }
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
    guard
      let member = node.calledExpression.as(MemberAccessExprSyntax.self),
      let base = member.base
    else { return .visitChildren }
    let method = member.declName.baseName.text
    if method == "makeViewModel", node.arguments.isEmpty, isRoutedFactory(base) {
      report(Syntax(member.declName), "routed-factory-without-router", "Let the routed host supply the router to this factory.")
    }
    if method == "run" || method == "runWithContext" || method == "enqueue" {
      checkEffect(node, base: base, method: method)
    }
    if
      includeIdioms, method == "all", types.matches(base.words, module: "VISOR", name: "ActionCompletion"),
      node.arguments.count == 1, let argument = node.arguments.first, argument.label == nil,
      let array = argument.expression.as(ArrayExprSyntax.self), array.elements.count < 2
    {
      warn(
        Syntax(member.declName),
        "redundant-action-completion",
        array.elements.isEmpty ? "Use ActionCompletion.completed for no work." : "Use the single completion directly.",
      )
    }
    return .visitChildren
  }

  override func visit(_ node: SequenceExprSyntax) -> SyntaxVisitorContinueKind {
    checkBindingRedispatch(node)
    if includeIdioms { checkTaskReplacement(node) }
    return .visitChildren
  }

  // MARK: Private

  private func checkObservationSource(_ node: PatternBindingSyntax, _ expression: ExprSyntax) {
    guard
      let type = node.typeAnnotation?.type,
      types.matches(Array(type.words.prefix { $0 != "<" }), module: "VISORObservation", name: "ObservationSource")
    else { return }
    if
      let call = expression.as(FunctionCallExprSyntax.self),
      let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.text == "constant"
    {
      if
        let base = member.base,
        !types.matches(Array(base.words.prefix { $0 != "<" }), module: "VISORObservation", name: "ObservationSource")
      { return }
    } else if
      let member = expression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.text == "source",
      let call = member.base?.as(FunctionCallExprSyntax.self),
      types.matches(
        Array(call.calledExpression.words.prefix { $0 != "<" }),
        module: "VISORObservation",
        name: "ObservationChannel",
      )
    {
      // A fresh producer also returns a new source identity on each read.
    } else {
      return
    }
    report(
      Syntax(expression),
      "unstable-observation-source",
      "Store the source or channel once so every read returns the same observation source.",
    )
  }

  private func checkModalIdentity(_ node: PatternBindingSyntax, _ expression: ExprSyntax) {
    guard
      node.pattern.words == ["id"], let call = expression.as(FunctionCallExprSyntax.self),
      call.arguments.isEmpty,
      types.matches(call.calledExpression.words, module: "Foundation", name: "UUID"),
      let variable = node.nearest(VariableDeclSyntax.self), variable.parent?.is(MemberBlockItemSyntax.self) == true,
      !variable.modifiers.contains(where: { ["static", "class"].contains($0.name.text) }),
      let owner = node.nearest(MemberBlockSyntax.self)?.parent,
      let inherited = (owner.as(EnumDeclSyntax.self)?.inheritanceClause ?? owner.as(StructDeclSyntax.self)?.inheritanceClause ??
        owner.as(ClassDeclSyntax.self)?.inheritanceClause ?? owner.as(ExtensionDeclSyntax.self)?.inheritanceClause)?
        .inheritedTypes,
      inherited.contains(where: { entry in
        ["SheetDestination", "FullScreenDestination"].contains {
          types.matches(entry.type.words, module: "VISOR", name: $0)
        }
      })
    else { return }
    report(
      Syntax(call),
      "unstable-modal-identity",
      "Create the destination ID once. A new UUID on each read changes the presentation identity.",
    )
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
    return words.contains("<") && types.matches(Array(words.prefix { $0 != "<" }), module: "VISOR", name: "ViewModelFactory")
  }
}
