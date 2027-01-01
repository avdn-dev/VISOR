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

/// The leftmost identifier in a simple member path such as `context.sut`.
func rootDeclReference(_ expression: ExprSyntax) -> DeclReferenceExprSyntax? {
  if let reference = expression.as(DeclReferenceExprSyntax.self) {
    return reference
  }
  guard let member = expression.as(MemberAccessExprSyntax.self), let base = member.base else { return nil }
  return rootDeclReference(base)
}

/// Strip surrounding parentheses when there is a single unlabelled element.
func unwrapParentheses(_ expression: ExprSyntax) -> ExprSyntax {
  var current = expression
  while
    let tuple = current.as(TupleExprSyntax.self),
    tuple.elements.count == 1,
    let element = tuple.elements.first,
    element.label == nil
  {
    current = element.expression
  }
  return current
}

/// A direct integer literal, without evaluating arithmetic or custom operators.
func isNonpositiveIntegerLiteral(_ expression: ExprSyntax) -> Bool {
  let value = unwrapParentheses(expression)
  if let prefix = value.as(PrefixOperatorExprSyntax.self) {
    if prefix.operator.text == "-" {
      return unwrapParentheses(prefix.expression).is(IntegerLiteralExprSyntax.self)
    }
    if prefix.operator.text == "+" {
      return isZeroIntegerLiteral(unwrapParentheses(prefix.expression))
    }
    return false
  }
  return isZeroIntegerLiteral(value)
}

private func isZeroIntegerLiteral(_ expression: ExprSyntax) -> Bool {
  guard let literal = expression.as(IntegerLiteralExprSyntax.self) else { return false }
  let digits = literal.literal.text.filter { $0 != "_" }
  let hasRadix = ["0x", "0b", "0o"].contains { digits.hasPrefix($0) }
  return digits.dropFirst(hasRadix ? 2 : 0).allSatisfy { $0 == "0" }
}

/// Strip a trailing `.init` and generic arguments from a constructor callee.
func constructorTypeWords(_ call: FunctionCallExprSyntax, annotatedType: TypeSyntax? = nil) -> [String] {
  var callee = call.calledExpression
  if
    let member = callee.as(MemberAccessExprSyntax.self),
    member.declName.baseName.text == "init"
  {
    guard let base = member.base else {
      return annotatedType.map { Array($0.words.prefix { $0 != "<" }) } ?? []
    }
    callee = base
  }
  if let generic = callee.as(GenericSpecializationExprSyntax.self) {
    callee = generic.expression
  }
  let words = callee.words
  guard !words.contains("<") else { return [] }
  return words
}

// MARK: - ImportedTypes

struct ImportedTypes {

  // MARK: Lifecycle

  init(_ tree: SourceFileSyntax) {
    let visitor = Declarations(viewMode: .sourceAccurate)
    visitor.walk(tree)
    modules = visitor.modules
    declaredTypes = visitor.declaredTypes
    models = visitor.models
    modalDestinations = visitor.modalDestinations
    observationSourceMembers = visitor.observationSourceMembers
    viewTypes = visitor.viewTypes
    lazyViewTypes = visitor.lazyViewTypes
    hasTestableVisorImport = visitor.hasTestableVisorImport
  }

  // MARK: Internal

  let modules: Set<String>
  let declaredTypes: Set<String>
  let models: Set<String>
  let modalDestinations: Set<String>
  let observationSourceMembers: Set<String>
  let viewTypes: Set<String>
  let lazyViewTypes: Set<String>
  let hasTestableVisorImport: Bool

  func matches(_ words: [String], module: String, name: String) -> Bool {
    guard modules.contains(module) else { return false }
    return words == [module, ".", name] || (words == [name] && !declaredTypes.contains(name))
  }

  func matches(_ words: [String], at node: some SyntaxProtocol, module: String, name: String) -> Bool {
    guard modules.contains(module) else { return false }
    if words == [module, ".", name] { return true }
    return words == [name] && !declaredTypes.contains(name) && !isShadowedInScope(name, at: node)
  }

  func matches(
    _ words: [String],
    at node: some SyntaxProtocol,
    modules allowedModules: Set<String>,
    qualifier: String,
    name: String,
  ) -> Bool {
    guard !modules.isDisjoint(with: allowedModules) else { return false }
    if words == [qualifier, ".", name] { return true }
    return words == [name] && !declaredTypes.contains(name) && !isShadowedInScope(name, at: node)
  }

  func isUnqualifiedSymbolShadowed(_ name: String, at node: some SyntaxProtocol) -> Bool {
    declaredTypes.contains(name) || isShadowedInScope(name, at: node)
  }
}

// MARK: - Declarations

private final class Declarations: SyntaxVisitor {

  // MARK: Internal

  var modules = Set<String>()
  var declaredTypes = Set<String>()
  var models = Set<String>()
  var modalDestinations = Set<String>()
  var observationSourceMembers = Set<String>()
  var viewTypes = Set<String>()
  var lazyViewTypes = Set<String>()
  var hasTestableVisorImport = false

  override func visit(_ node: ImportDeclSyntax) -> SyntaxVisitorContinueKind {
    if let module = node.path.first?.name.text {
      modules.insert(module)
      let isTestable = node.attributes.contains { element in
        element.as(AttributeSyntax.self)?.attributeName.trimmedDescription == "testable"
      }
      if isTestable, ["VISOR", "VISORObservation", "VISORTesting", "VISORTestDoubles"].contains(module) {
        hasTestableVisorImport = true
      }
      if
        node.importKindSpecifier != nil, let name = node.path.last?.name.text,
        !["VISOR", "VISORObservation", "VISORTestDoubles", "Foundation", "SwiftUI"].contains(module),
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
      })
    {
      models.insert(node.name.text)
    }
    recordModalConformance(typeName: node.name.text, inheritance: node.inheritanceClause)
    return .visitChildren
  }

  override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
    declaredTypes.insert(node.name.text)
    recordModalConformance(typeName: node.name.text, inheritance: node.inheritanceClause)
    let isLazyView = node.attributes.contains { element in
      guard let attribute = element.as(AttributeSyntax.self) else { return false }
      return [["LazyViewModel"], ["VISOR", ".", "LazyViewModel"]].contains(attribute.attributeName.words)
    }
    if isLazyView {
      lazyViewTypes.insert(node.name.text)
      viewTypes.insert(node.name.text)
    } else if
      let inherited = node.inheritanceClause?.inheritedTypes,
      inherited.contains(where: { entry in
        let base = entry.type.as(AttributedTypeSyntax.self)?.baseType ?? entry.type
        return base.words == ["View"] || base.words == ["SwiftUI", ".", "View"]
      })
    {
      viewTypes.insert(node.name.text)
    }
    return .visitChildren
  }

  override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
    declaredTypes.insert(node.name.text)
    recordModalConformance(typeName: node.name.text, inheritance: node.inheritanceClause)
    return .visitChildren
  }

  override func visit(_ node: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
    declaredTypes.insert(node.name.text)
    return .visitChildren
  }

  override func visit(_ node: ProtocolDeclSyntax) -> SyntaxVisitorContinueKind {
    declaredTypes.insert(node.name.text)
    return .visitChildren
  }

  override func visit(_ node: TypeAliasDeclSyntax) -> SyntaxVisitorContinueKind {
    declaredTypes.insert(node.name.text)
    return .visitChildren
  }

  override func visit(_ node: AssociatedTypeDeclSyntax) -> SyntaxVisitorContinueKind {
    declaredTypes.insert(node.name.text)
    return .visitChildren
  }

  override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
    if node.extendedType.words.count == 1, let typeName = node.extendedType.words.first {
      recordModalConformance(typeName: typeName, inheritance: node.inheritanceClause)
    }
    return .visitChildren
  }

  override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    // Only record top-level or member-level functions globally; local functions
    // are checked lexically per scope.
    if
      node.parent?.is(CodeBlockItemSyntax.self) == true,
      node.nearest(CodeBlockSyntax.self) == nil,
      node.nearest(ClosureExprSyntax.self) == nil,
      node.nearest(AccessorBlockSyntax.self) == nil
    {
      declaredTypes.insert(node.name.text)
    } else if node.parent?.is(MemberBlockItemSyntax.self) == true {
      declaredTypes.insert(node.name.text)
    }
    return .visitChildren
  }

  override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
    let isMember = node.parent?.is(MemberBlockItemSyntax.self) == true
    let isTopLevel = node.parent?.is(CodeBlockItemSyntax.self) == true &&
      node.nearest(CodeBlockSyntax.self) == nil &&
      node.nearest(ClosureExprSyntax.self) == nil &&
      node.nearest(AccessorBlockSyntax.self) == nil

    if isMember {
      let hasObservationState = node.attributes.contains { element in
        guard let attribute = element.as(AttributeSyntax.self) else { return false }
        return [["ObservationState"], ["VISORObservation", ".", "ObservationState"]].contains(attribute.attributeName.words)
      }
      for binding in node.bindings {
        guard let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text else { continue }
        if hasObservationState {
          observationSourceMembers.insert("\(name)Snapshots")
        } else if
          let type = binding.typeAnnotation?.type,
          [["ObservationSource"], ["VISORObservation", ".", "ObservationSource"]].contains(Array(type.words.prefix { $0 != "<" }))
        {
          observationSourceMembers.insert(name)
        }
      }
    }

    if isTopLevel {
      for binding in node.bindings {
        let finder = BoundPatternNames(viewMode: .sourceAccurate)
        finder.walk(binding.pattern)
        declaredTypes.formUnion(finder.names)
      }
    }
    return .visitChildren
  }

  // MARK: Private

  private func recordModalConformance(typeName: String, inheritance: InheritanceClauseSyntax?) {
    guard let inherited = inheritance?.inheritedTypes else { return }
    let matchesModal = inherited.contains { entry in
      let words = entry.type.words
      return [
        ["SheetDestination"],
        ["VISOR", ".", "SheetDestination"],
        ["FullScreenDestination"],
        ["VISOR", ".", "FullScreenDestination"],
        ["PresentableDestination"],
        ["VISOR", ".", "PresentableDestination"],
      ].contains(words)
    }
    if matchesModal {
      modalDestinations.insert(typeName)
    }
  }
}

// MARK: - BoundPatternNames

private final class BoundPatternNames: SyntaxVisitor {
  var names = Set<String>()

  override func visit(_ node: IdentifierPatternSyntax) -> SyntaxVisitorContinueKind {
    names.insert(node.identifier.text)
    return .skipChildren
  }
}

private func patternBindsName(_ name: String, in pattern: some SyntaxProtocol) -> Bool {
  let finder = BoundPatternNames(viewMode: .sourceAccurate)
  finder.walk(pattern)
  return finder.names.contains(name)
}

private func conditionsBindName(
  _ name: String,
  in conditions: ConditionElementListSyntax,
  before position: AbsolutePosition? = nil,
) -> Bool {
  for element in conditions {
    if let position, element.endPosition > position { break }
    switch element.condition {
    case .optionalBinding(let binding):
      if patternBindsName(name, in: binding.pattern) { return true }
    case .matchingPattern(let matching):
      if patternBindsName(name, in: matching.pattern) { return true }
    case .availability, .expression:
      continue
    @unknown default:
      continue
    }
  }
  return false
}

private func closureParametersBind(_ name: String, in clause: ClosureSignatureSyntax.ParameterClause) -> Bool {
  switch clause {
  case .simpleInput(let list):
    return list.contains { $0.name.text == name }
  case .parameterClause(let list):
    return list.parameters.contains { ($0.secondName ?? $0.firstName).text == name }
  @unknown default:
    return false
  }
}

private func genericParametersBind(_ name: String, in node: Syntax) -> Bool {
  let clause: GenericParameterClauseSyntax? =
    if let decl = node.as(FunctionDeclSyntax.self) {
      decl.genericParameterClause
    } else if let decl = node.as(InitializerDeclSyntax.self) {
      decl.genericParameterClause
    } else if let decl = node.as(ClassDeclSyntax.self) {
      decl.genericParameterClause
    } else if let decl = node.as(StructDeclSyntax.self) {
      decl.genericParameterClause
    } else if let decl = node.as(EnumDeclSyntax.self) {
      decl.genericParameterClause
    } else if let decl = node.as(ActorDeclSyntax.self) {
      decl.genericParameterClause
    } else if let decl = node.as(TypeAliasDeclSyntax.self) {
      decl.genericParameterClause
    } else if let decl = node.as(SubscriptDeclSyntax.self) {
      decl.genericParameterClause
    } else {
      nil
    }
  return clause?.parameters.contains(where: { $0.name.text == name }) == true
}

func isShadowedInScope(
  _ name: String,
  at expression: some SyntaxProtocol,
  stoppingAt scopeID: SyntaxIdentifier? = nil,
  ignoreShorthandCaptures: Bool = false,
) -> Bool {
  let position = expression.positionAfterSkippingLeadingTrivia
  var previous = Syntax(expression)
  var current = expression.parent
  while let node = current {
    if node.id == scopeID { return false }
    if genericParametersBind(name, in: node) { return true }
    if let items = node.as(CodeBlockItemListSyntax.self) {
      for item in items.reversed() where item.endPosition <= position {
        if let variable = item.item.as(VariableDeclSyntax.self) {
          if variable.bindings.contains(where: { patternBindsName(name, in: $0.pattern) }) { return true }
        } else if let function = item.item.as(FunctionDeclSyntax.self), function.name.text == name {
          return true
        } else if let statement = item.item.as(GuardStmtSyntax.self), conditionsBindName(name, in: statement.conditions) {
          return true
        }
      }
    }
    let parameters = node.as(FunctionDeclSyntax.self)?.signature.parameterClause ??
      node.as(InitializerDeclSyntax.self)?.signature.parameterClause
    if parameters?.parameters.contains(where: { ($0.secondName ?? $0.firstName).text == name }) == true {
      return true
    }
    if
      let closure = node.as(ClosureExprSyntax.self), let signature = closure.signature,
      expression.position >= closure.statements.position
    {
      if let parameterClause = signature.parameterClause, closureParametersBind(name, in: parameterClause) {
        return true
      }
      for capture in signature.capture?.items ?? [] {
        let words = capture.words.filter { $0 != "," }
        if ignoreShorthandCaptures, words == [name] { continue }
        if words.prefix(while: { $0 != "=" }).contains(name) { return true }
      }
    }
    if let branch = node.as(IfExprSyntax.self) {
      if previous.id == branch.body.id, conditionsBindName(name, in: branch.conditions) { return true }
      if previous.id == branch.conditions.id, conditionsBindName(name, in: branch.conditions, before: position) {
        return true
      }
    }
    if let loop = node.as(WhileStmtSyntax.self) {
      if previous.id == loop.body.id, conditionsBindName(name, in: loop.conditions) { return true }
      if previous.id == loop.conditions.id, conditionsBindName(name, in: loop.conditions, before: position) {
        return true
      }
    }
    if let branch = node.as(SwitchCaseSyntax.self), previous.id == branch.statements.id {
      if patternBindsName(name, in: branch.label) { return true }
    }
    if let clause = node.as(CatchClauseSyntax.self), previous.id == clause.body.id {
      if clause.catchItems.isEmpty, name == "error" { return true }
      if patternBindsName(name, in: clause.catchItems) { return true }
    }
    if let loop = node.as(ForStmtSyntax.self) {
      if previous.id == loop.body.id || previous.id == loop.whereClause?.id, patternBindsName(name, in: loop.pattern) {
        return true
      }
    }
    previous = node
    current = node.parent
  }
  return false
}

private func memberBinding(_ name: String, in members: MemberBlockSyntax) -> PatternBindingSyntax? {
  members.members.compactMap { $0.decl.as(VariableDeclSyntax.self) }.flatMap(\.bindings).first {
    $0.pattern.words == [name]
  }
}

func binding(of expression: ExprSyntax) -> PatternBindingSyntax? {
  declaration(of: expression)?.as(PatternBindingSyntax.self)
}

func isImmutableBinding(_ expression: ExprSyntax) -> Bool {
  guard let root = rootDeclReference(expression), let target = declaration(of: ExprSyntax(root)) else {
    return false
  }
  if let patternBinding = target.as(PatternBindingSyntax.self) {
    return patternBinding.accessorBlock == nil &&
      patternBinding.nearest(VariableDeclSyntax.self)?.bindingSpecifier.text == "let"
  }
  if let parameter = target.as(FunctionParameterSyntax.self) {
    return !parameter.type.words.contains("inout")
  }
  return false
}

/// Resolve direct local bindings, parameters and stored properties. Decline
/// ambiguous names introduced by a condition, a loop or a case pattern.
func declaration(of expression: ExprSyntax, implicitMember: String? = nil) -> Syntax? {
  guard
    let path = memberPath(expression), let name = path.last,
    path == [name] || path == ["self", name]
  else { return nil }
  let explicitSelf = path.count == 2
  let position = expression.positionAfterSkippingLeadingTrivia
  var previous = Syntax(expression)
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
        for item in items.reversed() where item.endPosition <= position {
          if let variable = item.item.as(VariableDeclSyntax.self) {
            for binding in variable.bindings where patternBindsName(name, in: binding.pattern) {
              return implicitMember == nil && binding.pattern.words == [name] ? Syntax(binding) : nil
            }
          }
          if let statement = item.item.as(GuardStmtSyntax.self), conditionsBindName(name, in: statement.conditions) {
            return nil
          }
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
        if let parameterClause = signature.parameterClause, closureParametersBind(name, in: parameterClause) {
          return nil
        }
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
      if let branch = node.as(IfExprSyntax.self) {
        if previous.id == branch.body.id, conditionsBindName(name, in: branch.conditions) { return nil }
        if previous.id == branch.conditions.id, conditionsBindName(name, in: branch.conditions, before: position) {
          return nil
        }
      }
      if let branch = node.as(SwitchCaseSyntax.self), previous.id == branch.statements.id {
        if patternBindsName(name, in: branch.label) { return nil }
      }
      if let loop = node.as(WhileStmtSyntax.self) {
        if previous.id == loop.body.id, conditionsBindName(name, in: loop.conditions) { return nil }
        if previous.id == loop.conditions.id, conditionsBindName(name, in: loop.conditions, before: position) {
          return nil
        }
      }
      if let clause = node.as(CatchClauseSyntax.self), previous.id == clause.body.id {
        if clause.catchItems.isEmpty, name == "error" { return nil }
        if patternBindsName(name, in: clause.catchItems) { return nil }
      }
      if let loop = node.as(ForStmtSyntax.self) {
        if previous.id == loop.body.id || previous.id == loop.whereClause?.id, patternBindsName(name, in: loop.pattern) {
          return nil
        }
      }
    }
    previous = node
    current = node.parent
  }
  return nil
}

/// Resolve the enclosing `@ViewModel` class name, including same-file extensions.
/// Stops at any nested type declaration so helper types inside a model are excluded.
func enclosingModelName(of node: some SyntaxProtocol, in types: ImportedTypes) -> String? {
  var current = node.parent
  while let ancestor = current {
    if let model = ancestor.as(ClassDeclSyntax.self) {
      return types.models.contains(model.name.text) ? model.name.text : nil
    }
    if let ext = ancestor.as(ExtensionDeclSyntax.self) {
      guard ext.extendedType.words.count == 1, let name = ext.extendedType.words.first else { return nil }
      return types.models.contains(name) ? name : nil
    }
    if ancestor.is(StructDeclSyntax.self) || ancestor.is(EnumDeclSyntax.self) || ancestor.is(ActorDeclSyntax.self) {
      return nil
    }
    current = ancestor.parent
  }
  return nil
}

func isObservationChannelExpression(_ expression: ExprSyntax, types: ImportedTypes) -> Bool {
  if let call = expression.as(FunctionCallExprSyntax.self) {
    let words = constructorTypeWords(call)
    return types.matches(words, at: call, module: "VISORObservation", name: "ObservationChannel")
  }
  guard let field = binding(of: expression) else { return false }
  if
    let type = field.typeAnnotation?.type,
    types.matches(Array(type.words.prefix { $0 != "<" }), at: expression, module: "VISORObservation", name: "ObservationChannel")
  {
    return true
  }
  if let initCall = field.initializer?.value.as(FunctionCallExprSyntax.self) {
    let words = constructorTypeWords(initCall, annotatedType: field.typeAnnotation?.type)
    return types.matches(words, at: initCall, module: "VISORObservation", name: "ObservationChannel")
  }
  return false
}

func isObservationSourceExpression(_ expression: ExprSyntax, types: ImportedTypes, requireModelMember: Bool = false) -> Bool {
  if
    let member = expression.as(MemberAccessExprSyntax.self),
    let base = member.base
  {
    let name = member.declName.baseName.text
    if name == "source", isObservationChannelExpression(base, types: types) {
      return true
    }
    if types.observationSourceMembers.contains(name) {
      return true
    }
  }
  guard let field = binding(of: expression) else { return false }
  if requireModelMember, field.nearest(VariableDeclSyntax.self)?.parent?.is(MemberBlockItemSyntax.self) != true {
    return false
  }
  if
    let type = field.typeAnnotation?.type,
    types.matches(Array(type.words.prefix { $0 != "<" }), at: expression, module: "VISORObservation", name: "ObservationSource")
  {
    return true
  }
  if let initialiser = field.initializer?.value {
    if
      let member = initialiser.as(MemberAccessExprSyntax.self),
      member.declName.baseName.text == "source",
      let base = member.base,
      isObservationChannelExpression(base, types: types)
    {
      return true
    }
    if
      let call = initialiser.as(FunctionCallExprSyntax.self),
      let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      let base = member.base,
      types.matches(Array(base.words.prefix { $0 != "<" }), at: call, module: "VISORObservation", name: "ObservationSource")
    {
      return true
    }
  }
  return false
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
