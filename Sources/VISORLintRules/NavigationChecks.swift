// Created by avdn-dev.

import SwiftSyntax

extension UsageVisitor {

  // MARK: Internal

  func checkRouterInView(_ view: StructDeclSyntax) {
    guard types.modules.contains("VISOR"), isSwiftUIViewStruct(view), !isAppStruct(view) else { return }

    for member in view.memberBlock.members {
      guard let variable = member.decl.as(VariableDeclSyntax.self) else { continue }
      if variable.modifiers.contains(where: { ["static", "class"].contains($0.name.text) }) { continue }
      let hasStateAttribute = variable.attributes.contains { element in
        guard let attribute = element.as(AttributeSyntax.self) else { return false }
        let words = attribute.attributeName.words
        return words == ["State"] || words == ["SwiftUI", ".", "State"]
      }
      for binding in variable.bindings {
        if
          !hasStateAttribute,
          binding.accessorBlock == nil,
          let initialiser = binding.initializer?.value,
          isRouterConstruction(initialiser, annotatedType: binding.typeAnnotation?.type)
        {
          emit(
            Syntax(initialiser),
            .unretainedRouterInView,
            "Retain Router in @State or inject it from a parent. Constructing a Router on view evaluation resets navigation state.",
          )
        }
        if let statements = getterStatements(binding) {
          let finder = RouterBodyConstructionFinder(types: types)
          finder.walk(statements)
          for call in finder.constructions {
            emit(
              Syntax(call),
              .unretainedRouterInView,
              "Retain Router in @State or inject it from a parent. Constructing a Router on view evaluation resets navigation state.",
            )
          }
        }
      }
    }
  }

  func checkDirectRouterInLazyView(_ view: StructDeclSyntax) {
    guard
      includeIdioms,
      types.modules.contains("VISOR"),
      isLazyViewStruct(view)
    else { return }

    var blocks = [view.memberBlock]
    if view.nearest(MemberBlockSyntax.self) == nil, let file = view.root.as(SourceFileSyntax.self) {
      let extensions = file.statements.compactMap { $0.item.as(ExtensionDeclSyntax.self) }
        .filter { $0.extendedType.words == [view.name.text] }
      blocks.append(contentsOf: extensions.map(\.memberBlock))
    }

    let scanner = LazyRouterScanner(types: types)
    for block in blocks {
      scanner.walk(block.members)
    }
    guard !scanner.mountsRouterContainer else { return }
    for node in scanner.directUsages {
      emit(
        node,
        .directRouterInLazyView,
        "Route navigation through the ViewModel's actions and a routed factory instead of accessing Router directly in a @LazyViewModel view.",
      )
    }
  }

  func checkDeepLinkScheme(_ call: FunctionCallExprSyntax) {
    guard
      types.modules.contains("VISOR"),
      let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.text == "configureDeepLinks",
      call.arguments.contains(where: { $0.label?.text == "parsers" }),
      let schemeArgument = call.arguments.first(where: { $0.label?.text == "scheme" }),
      let stringLiteral = schemeArgument.expression.as(StringLiteralExprSyntax.self),
      let value = stringLiteral.representedLiteralValue,
      !isInsideThrowsExpectation(call)
    else { return }

    guard !isValidRFC3986Scheme(value) else { return }
    emit(
      Syntax(schemeArgument.expression),
      .invalidDeepLinkScheme,
      "Use a valid RFC 3986 URL scheme starting with a letter and containing only letters, digits, '+', '-' or '.' (without '://').",
    )
  }

  func checkRouterContentClosures(_ call: FunctionCallExprSyntax) {
    guard includeIdioms, types.modules.contains("VISOR") else { return }
    let calleeWords = constructorTypeWords(call)
    guard
      types.matches(calleeWords, at: call, module: "VISOR", name: "RouterHost") ||
      types.matches(calleeWords, at: call, module: "VISOR", name: "RouterStack")
    else { return }

    let contentLabels: Set<String> = ["pushContent", "sheetContent", "fullScreenContent"]
    let orderedContentLabels = ["pushContent", "sheetContent", "fullScreenContent"]
    for argument in call.arguments where argument.label.map({ contentLabels.contains($0.text) }) == true {
      if isNonViewRouterContentExpression(argument.expression) {
        emit(
          Syntax(argument.expression),
          .nonViewRouterContentClosure,
          "Extract a dedicated View type and pass its initialiser (for example, PushContent.init) so SwiftUI can diff route content cleanly.",
        )
      }
    }
    if
      let trailingClosure = call.trailingClosure,
      call.additionalTrailingClosures.contains(where: {
        ["sheetContent", "fullScreenContent", "content"].contains($0.label.text)
      })
    {
      let providedLabels = Set(call.arguments.compactMap { $0.label?.text })
        .union(call.additionalTrailingClosures.map(\.label.text))
      let hasOmittedContentLabel = orderedContentLabels.contains { !providedLabels.contains($0) }
      if hasOmittedContentLabel, closureContainsControlFlow(trailingClosure) {
        emit(
          Syntax(trailingClosure),
          .nonViewRouterContentClosure,
          "Extract a dedicated View type and pass its initialiser (for example, PushContent.init) so SwiftUI can diff route content cleanly.",
        )
      }
    }
    for trailing in call.additionalTrailingClosures where contentLabels.contains(trailing.label.text) {
      if closureContainsControlFlow(trailing.closure) {
        emit(
          Syntax(trailing.closure),
          .nonViewRouterContentClosure,
          "Extract a dedicated View type and pass its initialiser (for example, PushContent.init) so SwiftUI can diff route content cleanly.",
        )
      }
    }
  }

  // MARK: Private

  private func isSwiftUIViewStruct(_ view: StructDeclSyntax) -> Bool {
    if isLazyViewStruct(view) { return true }
    guard let inherited = view.inheritanceClause?.inheritedTypes else { return false }
    return inherited.contains { entry in
      let base = entry.type.as(AttributedTypeSyntax.self)?.baseType ?? entry.type
      let words = base.words
      return words == ["View"] || words == ["SwiftUI", ".", "View"]
    }
  }

  private func isLazyViewStruct(_ view: StructDeclSyntax) -> Bool {
    view.attributes.contains { element in
      guard let attribute = element.as(AttributeSyntax.self) else { return false }
      return types.matches(attribute.attributeName.words, at: attribute, module: "VISOR", name: "LazyViewModel")
    }
  }

  private func isAppStruct(_ view: StructDeclSyntax) -> Bool {
    guard let inherited = view.inheritanceClause?.inheritedTypes else { return false }
    return inherited.contains { entry in
      let base = entry.type.as(AttributedTypeSyntax.self)?.baseType ?? entry.type
      let words = base.words
      return words == ["App"] || words == ["SwiftUI", ".", "App"]
    }
  }

  private func isRouterConstruction(_ expression: ExprSyntax, annotatedType: TypeSyntax? = nil) -> Bool {
    guard let call = expression.as(FunctionCallExprSyntax.self) else { return false }
    // Allow Router.preview(...) helper in preview wrappers.
    if
      let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.text == "preview"
    {
      return false
    }
    let words = constructorTypeWords(call, annotatedType: annotatedType)
    return types.matches(words, at: call, module: "VISOR", name: "Router")
  }

  private func isInsideThrowsExpectation(_ node: some SyntaxProtocol) -> Bool {
    var current = node.parent
    while let ancestor = current {
      if
        let macro = ancestor.as(MacroExpansionExprSyntax.self),
        ["expect", "require"].contains(macro.macroName.text),
        macro.arguments.contains(where: { $0.label?.text == "throws" })
      {
        return true
      }
      current = ancestor.parent
    }
    return false
  }

  private func isValidRFC3986Scheme(_ scheme: String) -> Bool {
    guard let first = scheme.utf8.first, isASCIILetter(first) else { return false }
    return scheme.utf8.dropFirst().allSatisfy { byte in
      isASCIILetter(byte) ||
        (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")) ||
        byte == UInt8(ascii: "+") ||
        byte == UInt8(ascii: "-") ||
        byte == UInt8(ascii: ".")
    }
  }

  private func isASCIILetter(_ byte: UInt8) -> Bool {
    (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z")) ||
      (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
  }

  private func isNonViewRouterContentExpression(_ expression: ExprSyntax) -> Bool {
    if let closure = expression.as(ClosureExprSyntax.self) {
      return closureContainsControlFlow(closure)
    }
    if let member = expression.as(MemberAccessExprSyntax.self) {
      return member.declName.baseName.text != "init"
    }
    if expression.is(DeclReferenceExprSyntax.self) {
      if let decl = declaration(of: expression) {
        if decl.is(FunctionParameterSyntax.self) { return false }
        if let binding = decl.as(PatternBindingSyntax.self), binding.accessorBlock == nil {
          return false
        }
      }
      return true
    }
    return false
  }

  private func closureContainsControlFlow(_ closure: ClosureExprSyntax) -> Bool {
    let finder = ControlFlowFinder(viewMode: .sourceAccurate)
    finder.walk(closure.statements)
    return finder.found
  }
}

// MARK: - RouterBodyConstructionFinder

private final class RouterBodyConstructionFinder: SyntaxVisitor {

  // MARK: Lifecycle

  init(types: ImportedTypes) {
    self.types = types
    super.init(viewMode: .sourceAccurate)
  }

  // MARK: Internal

  var constructions = [FunctionCallExprSyntax]()

  override func visit(_ call: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    if
      let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.text == "preview"
    {
      return .visitChildren
    }
    if isAssignmentRHS(call) {
      return .visitChildren
    }
    let annotatedType = call.parent?.as(InitializerClauseSyntax.self)?
      .parent?.as(PatternBindingSyntax.self)?
      .typeAnnotation?.type
    let words = constructorTypeWords(call, annotatedType: annotatedType)
    if types.matches(words, at: call, module: "VISOR", name: "Router") {
      constructions.append(call)
    }
    return .visitChildren
  }

  override func visit(_: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  override func visit(_: MacroExpansionExprSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  override func visit(_: MemberBlockSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  // MARK: Private

  private let types: ImportedTypes

  private func isAssignmentRHS(_ call: FunctionCallExprSyntax) -> Bool {
    guard
      let sequence = call.parent?.parent?.as(SequenceExprSyntax.self),
      let assignmentIndex = sequence.elements.firstIndex(where: { $0.is(AssignmentExprSyntax.self) }),
      let callIndex = sequence.elements.firstIndex(where: { $0.id == call.id })
    else { return false }
    return callIndex > assignmentIndex
  }
}

// MARK: - LazyRouterScanner

private final class LazyRouterScanner: SyntaxVisitor {

  // MARK: Lifecycle

  init(types: ImportedTypes) {
    self.types = types
    super.init(viewMode: .sourceAccurate)
  }

  // MARK: Internal

  var mountsRouterContainer = false
  var directUsages = [Syntax]()

  override func visit(_ variable: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
    for element in variable.attributes {
      guard
        let attribute = element.as(AttributeSyntax.self),
        ["Environment", "SwiftUI.Environment"].contains(attribute.attributeName.trimmedDescription),
        case .argumentList(let arguments) = attribute.arguments,
        let first = arguments.first?.expression.as(MemberAccessExprSyntax.self),
        first.declName.baseName.text == "self",
        let base = first.base
      else { continue }
      let words = Array(base.words.prefix { $0 != "<" })
      if types.matches(words, at: attribute, module: "VISOR", name: "Router") {
        directUsages.append(Syntax(attribute))
      }
    }
    return .visitChildren
  }

  override func visit(_ call: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    let words = constructorTypeWords(call)
    if
      types.matches(words, at: call, module: "VISOR", name: "RouterHost") ||
      types.matches(words, at: call, module: "VISOR", name: "RouterStack")
    {
      mountsRouterContainer = true
    } else if types.matches(words, at: call, module: "VISOR", name: "NavigationButton") {
      directUsages.append(Syntax(call.calledExpression))
    }
    return .visitChildren
  }

  override func visit(_: MemberBlockSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  // MARK: Private

  private let types: ImportedTypes
}

// MARK: - ControlFlowFinder

private final class ControlFlowFinder: SyntaxVisitor {
  var found = false

  override func visit(_: SwitchExprSyntax) -> SyntaxVisitorContinueKind {
    found = true
    return .skipChildren
  }

  override func visit(_: IfExprSyntax) -> SyntaxVisitorContinueKind {
    found = true
    return .skipChildren
  }

  override func visit(_: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  override func visit(_: MemberBlockSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }
}
