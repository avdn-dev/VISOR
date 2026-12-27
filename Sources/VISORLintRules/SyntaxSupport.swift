// Created by avdn-dev.

import SwiftSyntax

extension SyntaxProtocol {
  var words: [String] {
    tokens(viewMode: .sourceAccurate).map(\.text)
  }

  func nearest<Node: SyntaxProtocol>(_ type: Node.Type) -> Node? {
    var current = parent
    while let node = current {
      if let result = node.as(type) { return result }
      current = node.parent
    }
    return nil
  }
}

/// Only accept a simple name or a chain of named members.
func memberPath(_ expression: ExprSyntax?) -> [String]? {
  guard let expression else { return nil }
  if let reference = expression.as(DeclReferenceExprSyntax.self) {
    return [reference.baseName.text]
  }
  guard let member = expression.as(MemberAccessExprSyntax.self), let base = memberPath(member.base) else { return nil }
  return base + [member.declName.baseName.text]
}

/// A direct integer literal, without evaluating arithmetic or custom operators.
func isNonpositiveIntegerLiteral(_ expression: ExprSyntax) -> Bool {
  if let prefix = expression.as(PrefixOperatorExprSyntax.self) {
    return prefix.operator.text == "-" && prefix.expression.is(IntegerLiteralExprSyntax.self)
  }
  guard let literal = expression.as(IntegerLiteralExprSyntax.self) else { return false }
  let digits = literal.literal.text.filter { $0 != "_" }
  let hasRadix = ["0x", "0b", "0o"].contains { digits.hasPrefix($0) }
  return digits.dropFirst(hasRadix ? 2 : 0).allSatisfy { $0 == "0" }
}

// MARK: - ImportedTypes

struct ImportedTypes {
  init(_ tree: SourceFileSyntax) {
    let visitor = Declarations(viewMode: .sourceAccurate)
    visitor.walk(tree)
    modules = visitor.modules
    declaredTypes = visitor.declaredTypes
    models = visitor.models
  }

  let modules: Set<String>
  let declaredTypes: Set<String>
  let models: Set<String>

  func matches(_ words: [String], module: String, name: String) -> Bool {
    guard modules.contains(module) else { return false }
    return words == [module, ".", name] || (words == [name] && !declaredTypes.contains(name))
  }
}

// MARK: - Declarations

private final class Declarations: SyntaxVisitor {
  var modules = Set<String>()
  var declaredTypes = Set<String>()
  var models = Set<String>()

  override func visit(_ node: ImportDeclSyntax) -> SyntaxVisitorContinueKind {
    if let module = node.path.first?.name.text {
      modules.insert(module)
      if
        node.importKindSpecifier != nil, let name = node.path.last?.name.text,
        !["VISOR", "VISORObservation", "Foundation"].contains(module),
        !(module == "VISORTesting" && name == "observe"), !(module == "Testing" && name == "Test"),
        !(module == "_Concurrency" && name == "Task"), !(module == "Observation" && name == "withObservationTracking")
      { declaredTypes.insert(name) }
    }
    return .skipChildren
  }

  override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
    declaredTypes.insert(node.name.text)
    if
      node.attributes.contains(where: {
        guard let attribute = $0.as(AttributeSyntax.self) else { return false }
        return [["ViewModel"], ["VISOR", ".", "ViewModel"]].contains(attribute.attributeName.words)
      }) { models.insert(node.name.text) }
    return .visitChildren
  }

  override func visit(_ token: TokenSyntax) -> SyntaxVisitorContinueKind {
    guard case .identifier(let name) = token.tokenKind, let parent = token.parent else { return .skipChildren }
    if
      parent.asProtocol(NamedDeclSyntax.self)?.name == token ||
      parent.is(IdentifierPatternSyntax.self) || parent.is(GenericParameterSyntax.self) ||
      parent.is(ClosureShorthandParameterSyntax.self) ||
      parent.as(FunctionParameterSyntax.self).map({ ($0.secondName ?? $0.firstName) == token }) == true ||
      parent.as(ClosureParameterSyntax.self).map({ ($0.secondName ?? $0.firstName) == token }) == true
    { declaredTypes.insert(name) }
    return .skipChildren
  }
}

private func memberBinding(_ name: String, in members: MemberBlockSyntax) -> PatternBindingSyntax? {
  members.members.compactMap { $0.decl.as(VariableDeclSyntax.self) }.flatMap(\.bindings).first {
    $0.pattern.words == [name]
  }
}

func binding(of expression: ExprSyntax) -> PatternBindingSyntax? {
  declaration(of: expression)?.as(PatternBindingSyntax.self)
}

/// Resolve direct local bindings, parameters and stored properties. Decline
/// ambiguous names introduced by a condition, a loop or a case pattern.
func declaration(of expression: ExprSyntax, implicitMember: String? = nil) -> Syntax? {
  guard
    let path = memberPath(expression), let name = path.last,
    path == [name] || path == ["self", name]
  else { return nil }
  let explicitSelf = path.count == 2
  var current = expression.parent
  while let node = current {
    if let members = node.as(MemberBlockSyntax.self) {
      if let declared = memberBinding(name, in: members) {
        return implicitMember == nil ? Syntax(declared) : nil
      }
      return implicitMember == name ? Syntax(members) : nil
    }
    if !explicitSelf {
      if let items = node.as(CodeBlockItemListSyntax.self) {
        for item in items.reversed() where item.endPosition <= expression.positionAfterSkippingLeadingTrivia {
          if let variable = item.item.as(VariableDeclSyntax.self) {
            for binding in variable.bindings where binding.pattern.words.contains(name) {
              return implicitMember == nil && binding.pattern.words == [name] ? Syntax(binding) : nil
            }
          }
          if let statement = item.item.as(GuardStmtSyntax.self), statement.conditions.words.contains(name) { return nil }
        }
      }
      let parameters = node.as(FunctionDeclSyntax.self)?.signature.parameterClause ??
        node.as(InitializerDeclSyntax.self)?.signature.parameterClause
      if let parameter = parameters?.parameters.first(where: { ($0.secondName ?? $0.firstName).text == name }) {
        return implicitMember == nil ? Syntax(parameter) : nil
      }
      if
        let closure = node.as(ClosureExprSyntax.self), let signature = closure.signature,
        expression.position >= closure.statements.position
      {
        if signature.parameterClause?.words.contains(name) == true { return nil }
        // Evaluate capture initialisers in the outer scope. A shorthand
        // capture [queue] preserves the original immutable declaration.
        for capture in signature.capture?.items ?? [] {
          let words = capture.words.filter { $0 != "," }
          guard words != [name], words.prefix(while: { $0 != "=" }).contains(name) else { continue }
          guard capture.specifier == nil, words.starts(with: [name, "="]) else { return nil }
          // SwiftSyntax 604 wraps the previous expression in an initialiser.
          for child in capture.children(viewMode: .sourceAccurate) {
            if let value = child.as(InitializerClauseSyntax.self)?.value ?? child.as(ExprSyntax.self) {
              return declaration(of: value, implicitMember: implicitMember)
            }
          }
          return nil
        }
      }
      if let branch = node.as(IfExprSyntax.self), branch.conditions.words.contains(name) { return nil }
      if let branch = node.as(SwitchCaseSyntax.self), branch.label.words.contains(name) { return nil }
      if let loop = node.as(WhileStmtSyntax.self), loop.conditions.words.contains(name) { return nil }
      if let clause = node.as(CatchClauseSyntax.self), clause.catchItems.words.contains(name) { return nil }
      if let loop = node.as(ForStmtSyntax.self), loop.pattern.words.contains(name) { return nil }
    }
    current = node.parent
  }
  return nil
}

func getterStatements(_ binding: PatternBindingSyntax) -> CodeBlockItemListSyntax? {
  guard let accessors = binding.accessorBlock?.accessors else { return nil }
  return switch accessors {
  case .getter(let body): body
  case .accessors(let list): list.first(where: { $0.accessorSpecifier.text == "get" })?.body?.statements
  @unknown default: nil
  }
}

func returnedExpression(_ binding: PatternBindingSyntax) -> ExprSyntax? {
  getterStatements(binding).flatMap(singleExpression)
}

func singleExpression(_ statements: CodeBlockItemListSyntax) -> ExprSyntax? {
  guard statements.count == 1, let statement = statements.first else { return nil }
  return resultExpression(statement)
}

func resultExpression(_ statement: CodeBlockItemSyntax) -> ExprSyntax? {
  let item = statement.item
  return item.as(ReturnStmtSyntax.self)?.expression ?? item.as(ExpressionStmtSyntax.self)?.expression ?? item.as(ExprSyntax.self)
}
