import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxMacros
import VISORMacroSupport

// MARK: - ViewModelFixIt

private enum ViewModelFixIt: String, FixItMessage {
  case addMainActor
  case makeFinal

  var message: String {
    switch self {
    case .addMainActor: "add '@MainActor'"
    case .makeFinal: "make the ViewModel final"
    }
  }

  var fixItID: MessageID {
    MessageID(domain: "VISOR", id: rawValue)
  }
}

extension MacroExpansionContext {
  var isDirectViewModelStateContext: Bool {
    let classes = lexicalContext.compactMap { $0.as(ClassDeclSyntax.self) }
    guard classes.count >= 2 else { return false }
    return classes[0].name.text == "State" &&
      classes[1].attributes.visorContains(named: "ViewModel")
  }

  var isDirectViewModelContext: Bool {
    guard let type = lexicalContext.first?.as(ClassDeclSyntax.self) else {
      return false
    }
    return type.attributes.visorContains(named: "ViewModel")
  }
}

// MARK: - ViewModelDependency

private struct ViewModelDependency {
  let name: String
  let parameterType: String
}

// MARK: - StateInitialisationArgument

private struct StateInitialisationArgument {
  let label: String?
  let source: ExprSyntax
  let selection: ExprSyntax?
}

// MARK: - StateInitialisation

private struct StateInitialisation {
  let snapshotReads: [String]
  let arguments: [String]
}

// MARK: - ViewModelSynthesisPlan

private struct ViewModelSynthesisPlan {
  let stateDeclaration: DeclSyntax?
  let initialiserDeclaration: DeclSyntax?
}

private func viewModelInitialiserParameterType(
  for type: TypeSyntax
) -> String {
  let typeString = type.trimmedDescription
  guard type.isTopLevelViewModelFunctionType else { return typeString }
  guard !type.hasTopLevelEscapingAttribute else { return typeString }
  return "@escaping \(typeString)"
}

extension TypeSyntax {
  fileprivate var isTopLevelViewModelFunctionType: Bool {
    if self.is(FunctionTypeSyntax.self) { return true }
    if let attributedType = self.as(AttributedTypeSyntax.self) {
      return attributedType.baseType.isTopLevelViewModelFunctionType
    }
    if
      let tupleType = self.as(TupleTypeSyntax.self),
      tupleType.elements.count == 1,
      let element = tupleType.elements.first
    {
      return element.type.isTopLevelViewModelFunctionType
    }
    return false
  }

  fileprivate var hasTopLevelEscapingAttribute: Bool {
    if let attributedType = self.as(AttributedTypeSyntax.self) {
      let hasEscaping = attributedType.attributes.contains { element in
        element.as(AttributeSyntax.self)?.attributeName.trimmedDescription == "escaping"
      }
      return hasEscaping || attributedType.baseType.hasTopLevelEscapingAttribute
    }
    if
      let tupleType = self.as(TupleTypeSyntax.self),
      tupleType.elements.count == 1,
      let element = tupleType.elements.first
    {
      return element.type.hasTopLevelEscapingAttribute
    }
    return false
  }

  fileprivate var hasImplicitNilInitialValue: Bool {
    if
      self.is(OptionalTypeSyntax.self) ||
      self.is(ImplicitlyUnwrappedOptionalTypeSyntax.self)
    {
      return true
    }
    if let identifier = self.as(IdentifierTypeSyntax.self) {
      return identifier.name.text == "Optional" &&
        identifier.genericArgumentClause?.arguments.count == 1
    }
    guard
      let member = self.as(MemberTypeSyntax.self),
      member.name.text == "Optional",
      member.genericArgumentClause?.arguments.count == 1,
      let base = member.baseType.as(IdentifierTypeSyntax.self)
    else {
      return false
    }
    return base.name.text == "Swift" && base.genericArgumentClause == nil
  }

  fileprivate var isViewModelStateType: Bool {
    guard let identifier = self.as(IdentifierTypeSyntax.self) else {
      return false
    }
    return identifier.name.text == "State" &&
      identifier.genericArgumentClause == nil
  }
}

extension ExprSyntax {
  fileprivate var isViewModelStateInitialiserReference: Bool {
    if let reference = self.as(DeclReferenceExprSyntax.self) {
      return reference.baseName.text == "State"
    }
    guard
      let member = self.as(MemberAccessExprSyntax.self),
      member.declName.baseName.text == "init",
      let base = member.base?.as(DeclReferenceExprSyntax.self)
    else {
      return false
    }
    return base.baseName.text == "State"
  }
}

extension MemberBlockItemListSyntax {
  var visorHasUnconditionalDeinitialiser: Bool {
    contains { $0.decl.is(DeinitializerDeclSyntax.self) }
  }

  var visorConditionalDeinitialisers: [DeinitializerDeclSyntax] {
    flatMap { member -> [DeinitializerDeclSyntax] in
      guard let conditional = member.decl.as(IfConfigDeclSyntax.self) else {
        return []
      }
      return conditional.clauses.flatMap { clause -> [DeinitializerDeclSyntax] in
        guard case .decls(let members) = clause.elements else { return [] }
        return members.compactMap {
          $0.decl.as(DeinitializerDeclSyntax.self)
        } + members.visorConditionalDeinitialisers
      }
    }
  }
}

extension ClassDeclSyntax {
  var hasExplicitDeinitialiser: Bool {
    memberBlock.members.visorHasUnconditionalDeinitialiser
  }

  var conditionalDeinitialisers: [DeinitializerDeclSyntax] {
    memberBlock.members.visorConditionalDeinitialisers
  }
}

extension ClassDeclSyntax {

  // MARK: Fileprivate

  fileprivate var nestedViewModelState: ClassDeclSyntax? {
    memberBlock.members.compactMap {
      $0.decl.as(ClassDeclSyntax.self)
    }.first { $0.name.text == "State" }
  }

  fileprivate var hasExplicitMainActor: Bool {
    attributes.visorContains(named: "MainActor")
  }

  fileprivate var declaredViewModelStateProperty: VariableDeclSyntax? {
    memberBlock.members.compactMap {
      $0.decl.as(VariableDeclSyntax.self)
    }.first { variable in
      variable.bindings.contains { binding in
        binding.pattern.as(IdentifierPatternSyntax.self)?
          .identifier.text == "state"
      }
    }
  }

  fileprivate var generatedMemberAccessPrefix: String {
    switch accessLevel(of: self) {
    case "open", "public":
      "public "
    case "package":
      "package "
    default:
      ""
    }
  }

  fileprivate var hasConformanceCompatibleStateVisibility: Bool {
    let access = accessLevel(of: self)
    guard access == "public" || access == "package" else { return true }
    guard let state = nestedViewModelState else { return false }
    let stateAccess = accessLevel(of: state)
    let stateMatches =
      if access == "public" {
        stateAccess == "public"
      } else {
        stateAccess == "package" || stateAccess == "public"
      }
    guard stateMatches else { return false }
    if let stateProperty = stableViewModelStateProperty {
      let propertyPrefix = stateProperty.modifiers.stateFieldAccessPrefix
      return access == "public"
        ? propertyPrefix == "public "
        : (propertyPrefix == "package " || propertyPrefix == "public ")
    }
    return viewModelSynthesisPlan(state: state)?.stateDeclaration != nil
  }

  fileprivate func viewModelSynthesisPlan(
    state: ClassDeclSyntax
  ) -> ViewModelSynthesisPlan? {
    if
      declaredViewModelStateProperty != nil,
      stableViewModelStateProperty == nil
    {
      return nil
    }

    if hasExplicitViewModelInitialiser {
      guard stableViewModelStateProperty != nil else { return nil }
      return ViewModelSynthesisPlan(
        stateDeclaration: nil,
        initialiserDeclaration: nil,
      )
    }

    guard let dependencies = synthesisedViewModelDependencies else {
      return nil
    }

    let generatesState = stableViewModelStateProperty == nil
    let authoredStateNeedsAssignment = stableViewModelStateProperty?
      .bindings.first?.initializer == nil
    let needsStateInitialisation = generatesState || authoredStateNeedsAssignment

    let stateInitialisation: StateInitialisation?
    if needsStateInitialisation {
      guard
        let initialisation = synthesisedStateInitialisation(
          state: state,
          dependencies: dependencies,
        )
      else {
        return nil
      }
      stateInitialisation = initialisation
    } else {
      stateInitialisation = nil
    }

    let prefix = generatedMemberAccessPrefix
    let stateDeclaration: DeclSyntax? = generatesState
      ? DeclSyntax(stringLiteral: "\(prefix)let state: State")
      : nil

    guard !dependencies.isEmpty || needsStateInitialisation else {
      return ViewModelSynthesisPlan(
        stateDeclaration: stateDeclaration,
        initialiserDeclaration: nil,
      )
    }

    let parameters = dependencies.map {
      "\($0.name): \($0.parameterType)"
    }.joined(separator: ", ")
    var body = dependencies.map { "self.\($0.name) = \($0.name)" }

    if let stateInitialisation {
      body.append(contentsOf: stateInitialisation.snapshotReads)
      if stateInitialisation.arguments.isEmpty {
        body.append("self.state = State()")
      } else {
        let arguments = stateInitialisation.arguments
          .joined(separator: ",\n  ")
        body.append("""
          self.state = State(
            \(arguments))
          """)
      }
    }

    let bodySource = body.joined(separator: "\n")
    let initialiser = DeclSyntax(stringLiteral: """
      \(prefix)init(\(parameters)) {
        \(bodySource)
      }
      """)
    return ViewModelSynthesisPlan(
      stateDeclaration: stateDeclaration,
      initialiserDeclaration: initialiser,
    )
  }

  fileprivate func hasStableOrSynthesisedState(state: ClassDeclSyntax) -> Bool {
    stableViewModelStateProperty != nil ||
      viewModelSynthesisPlan(state: state)?.stateDeclaration != nil
  }

  // MARK: Private

  private var stableViewModelStateProperty: VariableDeclSyntax? {
    memberBlock.members.compactMap {
      $0.decl.as(VariableDeclSyntax.self)
    }.first { variable in
      variable.bindingSpecifier.text == "let" &&
        !variable.modifiers.hasStateTypeStorageModifier &&
        variable.bindings.count == 1 &&
        variable.bindings.contains { binding in
          guard
            binding.accessorBlock == nil,
            binding.pattern.as(IdentifierPatternSyntax.self)?
              .identifier.text == "state"
          else {
            return false
          }
          if binding.typeAnnotation?.type.isViewModelStateType == true {
            return true
          }
          guard
            let call = binding.initializer?.value.as(
              FunctionCallExprSyntax.self
            )
          else {
            return false
          }
          return call.calledExpression.isViewModelStateInitialiserReference
        }
    }
  }

  private var hasExplicitViewModelInitialiser: Bool {
    memberBlock.members.contains { $0.decl.is(InitializerDeclSyntax.self) }
  }

  private var synthesisedViewModelDependencies: [ViewModelDependency]? {
    var dependencies = [ViewModelDependency]()

    for member in memberBlock.members {
      guard let variable = member.decl.as(VariableDeclSyntax.self) else {
        continue
      }
      if
        variable.modifiers.contains(where: {
          $0.name.text == "static" || $0.name.text == "class"
        })
      {
        continue
      }

      for binding in variable.bindings where
        binding.accessorBlock == nil && binding.initializer == nil
      {
        if variable.bindingSpecifier.text == "var" {
          guard binding.typeAnnotation?.type.hasImplicitNilInitialValue == true
          else {
            return nil
          }
          continue
        }
        guard
          variable.bindingSpecifier.text == "let",
          let identifier = binding.pattern.as(IdentifierPatternSyntax.self),
          let type = binding.typeAnnotation?.type
        else {
          return nil
        }
        let name = identifier.identifier.text
        if name == "state" { continue }
        dependencies.append(ViewModelDependency(
          name: name,
          parameterType: viewModelInitialiserParameterType(for: type),
        ))
      }
    }

    return dependencies
  }

  private func synthesisedStateInitialisation(
    state: ClassDeclSyntax,
    dependencies: [ViewModelDependency],
  ) -> StateInitialisation? {
    let initialisers = state.memberBlock.members.compactMap {
      $0.decl.as(InitializerDeclSyntax.self)
    }

    if initialisers.isEmpty {
      guard stateCanUseImplicitInitialiser(state) else { return nil }
      return StateInitialisation(snapshotReads: [], arguments: [])
    }

    guard initialisers.count == 1, let initialiser = initialisers.first else {
      return nil
    }
    guard
      initialiser.optionalMark == nil,
      initialiser.genericParameterClause == nil,
      initialiser.signature.effectSpecifiers == nil
    else {
      return nil
    }

    let dependencyNames = Set(dependencies.map(\.name))
    let bounds = sourceBoundStateFields(in: state)
    var arguments = [StateInitialisationArgument]()

    for parameter in initialiser.signature.parameterClause.parameters {
      guard parameter.ellipsis == nil else { return nil }
      let internalName = parameter.secondName?.text
        ?? parameter.firstName.text
      if let bound = bounds[internalName] {
        guard
          sourceAccessComponents(
            from: bound.source,
            dependencyNames: dependencyNames,
          ) != nil
        else {
          return nil
        }
        arguments.append(StateInitialisationArgument(
          label: parameter.firstName.text == "_"
            ? nil
            : parameter.firstName.text,
          source: bound.source,
          selection: bound.selection,
        ))
      } else if parameter.defaultValue == nil {
        return nil
      }
    }

    var sources = [[String]]()
    func sourceIndex(for argument: StateInitialisationArgument) -> Int? {
      guard
        let accessComponents = sourceAccessComponents(
          from: argument.source,
          dependencyNames: dependencyNames,
        )
      else {
        return nil
      }
      if let index = sources.firstIndex(of: accessComponents) {
        return index
      }
      sources.append(accessComponents)
      return sources.index(before: sources.endIndex)
    }

    var renderedArguments = [String]()
    for argument in arguments {
      guard let index = sourceIndex(for: argument) else { return nil }
      let snapshot = "_visorInitialSource\(index)"
      let value = argument.selection.map {
        "\(snapshot)[keyPath: \($0.trimmedDescription)]"
      } ?? snapshot
      renderedArguments.append(argument.label.map {
        "\($0): \(value)"
      } ?? value)
    }

    let reads = sources.enumerated().map { index, accessComponents in
      "let _visorInitialSource\(index) = " +
        "\(accessComponents.joined(separator: ".")).currentSnapshot()"
    }
    return StateInitialisation(
      snapshotReads: reads,
      arguments: renderedArguments,
    )
  }

  private func sourceBoundStateFields(
    in state: ClassDeclSyntax
  ) -> [String: SourceObservationSelection] {
    var fields = [String: SourceObservationSelection]()
    for member in state.memberBlock.members {
      guard
        let variable = member.decl.as(VariableDeclSyntax.self),
        let attribute = variable.attributes.visorAttribute(named: "Bound"),
        let observation = attribute.sourceObservationSelection,
        let binding = variable.bindings.first,
        let identifier = binding.pattern.as(IdentifierPatternSyntax.self)
      else {
        continue
      }
      fields[identifier.identifier.text] = observation
    }
    return fields
  }

  private func stateCanUseImplicitInitialiser(
    _ state: ClassDeclSyntax
  ) -> Bool {
    for member in state.memberBlock.members {
      guard let variable = member.decl.as(VariableDeclSyntax.self) else {
        continue
      }
      if
        variable.modifiers.contains(where: {
          $0.name.text == "static" || $0.name.text == "class"
        })
      {
        continue
      }
      if
        variable.bindings.contains(where: {
          $0.accessorBlock == nil &&
            $0.initializer == nil &&
            $0.typeAnnotation?.type.hasImplicitNilInitialValue != true
        })
      {
        return false
      }
    }
    return true
  }

  private func sourceAccessComponents(
    from expression: ExprSyntax,
    dependencyNames: Set<String>,
  ) -> [String]? {
    guard
      let components = keyPathPropertyComponents(
        from: expression,
        ownerName: name.text,
      ),
      let dependency = components.first,
      dependencyNames.contains(dependency)
    else {
      return nil
    }
    return components
  }

}

// MARK: - ViewModelMacro

public struct ViewModelMacro: MemberMacro, MemberAttributeMacro, ExtensionMacro {

  // MARK: Public

  public static func expansion(
    of _: AttributeSyntax,
    providingMembersOf declaration: some DeclGroupSyntax,
    conformingTo _: [TypeSyntax],
    in context: some MacroExpansionContext,
  ) throws -> [DeclSyntax] {
    guard let viewModel = declaration.as(ClassDeclSyntax.self) else {
      context.diagnose(Diagnostic(
        node: Syntax(declaration),
        message: VISORDiagnostic.notAClass,
      ))
      return []
    }
    guard viewModel.modifiers.contains(where: { $0.name.text == "final" }) else {
      let position = viewModel.classKeyword.positionAfterSkippingLeadingTrivia
      var changes: [FixIt.Change] = [
        .replaceText(
          range: position..<position,
          with: "final ",
          in: Syntax(viewModel),
        )
      ]
      if let modifier = viewModel.modifiers.first(where: { $0.name.text == "open" }) {
        changes.append(.replaceText(
          range: modifier.name.positionAfterSkippingLeadingTrivia..<modifier.name.endPositionBeforeTrailingTrivia,
          with: "public",
          in: Syntax(viewModel),
        ))
      }
      context.diagnose(Diagnostic(
        node: Syntax(viewModel.name),
        message: VISORDiagnostic.viewModelRequiresFinal,
        fixIts: [FixIt(message: ViewModelFixIt.makeFinal, changes: changes)],
      ))
      return []
    }
    guard viewModel.attributes.visorContains(named: AttributeName.observable)
    else {
      context.diagnose(Diagnostic(
        node: Syntax(declaration),
        message: VISORDiagnostic.missingObservable,
      ))
      return []
    }
    guard let state = viewModel.nestedViewModelState else {
      context.diagnose(Diagnostic(
        node: Syntax(declaration),
        message: VISORDiagnostic.missingState,
      ))
      return []
    }
    guard state.modifiers.contains(where: { $0.name.text == "final" }) else {
      context.diagnose(Diagnostic(
        node: Syntax(state),
        message: VISORDiagnostic.stateClassNotFinal,
      ))
      return []
    }
    guard !state.attributes.visorContains(named: AttributeName.observable) else {
      context.diagnose(Diagnostic(
        node: Syntax(state),
        message: VISORDiagnostic.sourceObservationRequiresPlainState,
      ))
      return []
    }

    let sourceObservationAnalysis = SourceObservationAnalysis(
      viewModel: viewModel,
      state: state,
    )
    return sourceObservationMembers(
      for: viewModel,
      state: state,
      analysis: ClassAnalysis(viewModel),
      sourceObservationAnalysis: sourceObservationAnalysis,
      in: context,
    )
  }

  public static func expansion(
    of _: AttributeSyntax,
    attachedTo declaration: some DeclGroupSyntax,
    providingAttributesFor member: some DeclSyntaxProtocol,
    in _: some MacroExpansionContext,
  ) throws -> [AttributeSyntax] {
    guard
      let viewModel = declaration.as(ClassDeclSyntax.self),
      viewModel.modifiers.contains(where: { $0.name.text == "final" }),
      let state = member.as(ClassDeclSyntax.self),
      state.name.text == "State",
      !state.attributes.visorContains(named: AttributeName.observable),
      state.modifiers.contains(where: { $0.name.text == "final" }),
      viewModel.hasExplicitMainActor,
      viewModel.attributes.visorContains(named: AttributeName.observable),
      viewModel.hasStableOrSynthesisedState(state: state),
      viewModel.hasConformanceCompatibleStateVisibility,
      viewModel.conditionalDeinitialisers.isEmpty,
      state.conditionalDeinitialisers.isEmpty
    else {
      return []
    }
    let sourceObservationAnalysis = SourceObservationAnalysis(
      viewModel: viewModel,
      state: state,
    )
    guard !sourceObservationAnalysis.hasRejectedDeclaration else { return [] }

    var attributes: [AttributeSyntax] = ["@VISOR._ViewModelState"]
    if !state.hasExplicitMainActor {
      attributes.insert("@MainActor", at: 0)
    }
    return attributes
  }

  public static func expansion(
    of _: AttributeSyntax,
    attachedTo declaration: some DeclGroupSyntax,
    providingExtensionsOf type: some TypeSyntaxProtocol,
    conformingTo _: [TypeSyntax],
    in context: some MacroExpansionContext,
  ) throws -> [ExtensionDeclSyntax] {
    guard
      let viewModel = declaration.as(ClassDeclSyntax.self),
      viewModel.modifiers.contains(where: { $0.name.text == "final" }),
      let state = viewModel.nestedViewModelState
    else {
      return []
    }
    guard viewModel.hasExplicitMainActor else {
      let position = viewModel.positionAfterSkippingLeadingTrivia
      context.diagnose(Diagnostic(
        node: Syntax(viewModel.name),
        message: VISORDiagnostic.viewModelRequiresMainActor,
        fixIts: [
          FixIt(
            message: ViewModelFixIt.addMainActor,
            changes: [
              .replaceText(
                range: position..<position,
                with: "@MainActor\n",
                in: Syntax(viewModel),
              )
            ],
          )
        ],
      ))
      return []
    }
    guard
      viewModel.attributes.visorContains(named: AttributeName.observable),
      !state.attributes.visorContains(named: AttributeName.observable),
      state.modifiers.contains(where: { $0.name.text == "final" }),
      !state.hasRejectedStateField,
      viewModel.conditionalDeinitialisers.isEmpty,
      state.conditionalDeinitialisers.isEmpty,
      viewModel.hasStableOrSynthesisedState(state: state),
      viewModel.hasConformanceCompatibleStateVisibility
    else {
      return []
    }
    let sourceObservationAnalysis = SourceObservationAnalysis(
      viewModel: viewModel,
      state: state,
    )
    guard !sourceObservationAnalysis.hasRejectedDeclaration else { return [] }

    return [makeProtocolExtension(for: type, conformingTo: "ViewModel")]
  }

  // MARK: Private

  private static func sourceObservationMembers(
    for viewModel: ClassDeclSyntax,
    state: ClassDeclSyntax,
    analysis: ClassAnalysis,
    sourceObservationAnalysis: SourceObservationAnalysis,
    in context: some MacroExpansionContext,
  ) -> [DeclSyntax] {
    for deinitialiser in viewModel.conditionalDeinitialisers {
      context.diagnose(Diagnostic(
        node: Syntax(deinitialiser),
        message: VISORDiagnostic.conditionalDeinitialiserUnsupported,
      ))
    }
    for deinitialiser in state.conditionalDeinitialisers {
      context.diagnose(Diagnostic(
        node: Syntax(deinitialiser),
        message: VISORDiagnostic.conditionalDeinitialiserUnsupported,
      ))
    }
    guard
      viewModel.conditionalDeinitialisers.isEmpty,
      state.conditionalDeinitialisers.isEmpty
    else {
      return []
    }

    if sourceObservationAnalysis.hasRejectedDeclaration {
      sourceObservationAnalysis.diagnose(in: context)
      return []
    }

    guard viewModel.hasExplicitMainActor, !state.hasRejectedStateField else {
      return []
    }

    let synthesisPlan = viewModel.viewModelSynthesisPlan(state: state)
    guard viewModel.hasStableOrSynthesisedState(state: state) else {
      let diagnosticNode = viewModel.declaredViewModelStateProperty
        .map(Syntax.init) ?? Syntax(viewModel)
      context.diagnose(Diagnostic(
        node: diagnosticNode,
        message: viewModel.declaredViewModelStateProperty == nil
          ? VISORDiagnostic.viewModelRequiresInitialisation
          : VISORDiagnostic.viewModelRequiresStableState,
      ))
      return []
    }

    guard viewModel.hasConformanceCompatibleStateVisibility else {
      let access = accessLevel(of: viewModel)
      context.diagnose(Diagnostic(
        node: Syntax(viewModel),
        message: access == "package"
          ? VISORDiagnostic.viewModelRequiresPackageVisibleState
          : VISORDiagnostic.viewModelRequiresVisibleState,
      ))
      return []
    }

    if analysis.hasActionEnum, !analysis.hasHandleMethod {
      context.diagnose(Diagnostic(
        node: Syntax(viewModel),
        message: VISORDiagnostic.actionWithoutHandle,
      ))
    }
    if analysis.handleHasWrongLabel {
      context.diagnose(Diagnostic(
        node: Syntax(viewModel),
        message: VISORDiagnostic.handleWrongLabel,
      ))
    }

    let stateBindings = StateBindingAnalysis(viewModel: viewModel, state: state)
    stateBindings.diagnose(in: context)
    guard stateBindings.isValid else { return [] }

    let bindingMemberNames = ["bindings", "_VISORBindingSelectors", "_visorBindingSelectors", "_visorBindings"] +
      stateBindings.bindings.map { "_visorBinding_\($0.fieldName)" }
    if let collision = bindingMemberNames.first(where: { viewModel.hasMemberNamed($0) }) {
      context.diagnose(Diagnostic(
        node: Syntax(viewModel),
        message: BindingNamespaceDiagnostic(macroName: "ViewModel", name: collision),
      ))
      return []
    }

    let groups = sourceObservationAnalysis.groups

    let prefix = viewModel.generatedMemberAccessPrefix
    var members: [DeclSyntax] = [
      DeclSyntax(stringLiteral:
        "\(prefix)typealias Factory = ViewModelFactory<\(viewModel.name.text)>"),
      DeclSyntax(stringLiteral:
        "\(prefix)typealias ActionSender = ViewModelActionSender<\(viewModel.name.text)>"),
      DeclSyntax(stringLiteral:
        "\(prefix)let _visorObservationOwnership = " +
          "VISOR._ViewModelObservationOwnership()"),
    ]

    if let stateDeclaration = synthesisPlan?.stateDeclaration {
      members.append(stateDeclaration)
    }
    if let initialiserDeclaration = synthesisPlan?.initialiserDeclaration {
      members.append(initialiserDeclaration)
    }

    members.append(contentsOf: viewModelBindingMembers(
      viewModel: viewModel,
      bindings: stateBindings.bindings,
      accessPrefix: prefix,
    ))

    // Swift 6.2.4 can crash in release builds while synthesising destruction
    // for explicitly MainActor-isolated macro-expanded classes. An explicit
    // empty deinitialiser avoids that optimiser defect and remains inert at
    // runtime. Preserve any user-authored deinitialiser unchanged.
    if !viewModel.hasExplicitDeinitialiser {
      members.append("deinit {}")
    }

    guard !groups.isEmpty else { return members }

    let recipes = groups.map { group in
      let projections = group.bounds.map { bound in
        let value = bound.selection.map {
          "snapshot[keyPath: \($0.trimmedDescription)]"
        } ?? "snapshot"
        return """
          { [weak self] snapshot in
            guard let self else { return }
            self.updateState(\\.\(bound.fieldName), to: \(value))
          }
          """
      }.joined(separator: ",\n")

      let reactions = group.reactions.map { reaction in
        let value = reaction.selection.map {
          "snapshot[keyPath: \($0.trimmedDescription)]"
        } ?? "snapshot"
        let argument = reaction.argumentLabel.map {
          "\($0): \(value)"
        } ?? value
        let awaitPrefix = reaction.isAsync ? "await " : ""
        return """
          { [weak self] snapshot in
            guard let self else { return }
            \(awaitPrefix)self.\(reaction.methodName)(\(argument))
          }
          """
      }.joined(separator: ",\n")

      return """
        visitor.add(
          source: self[keyPath: \(group.source.trimmedDescription)],
          projections: [
            \(projections)
          ],
          initialReactions: [
            \(reactions)
          ])
        """
    }.joined(separator: "\n")

    members.append(DeclSyntax(stringLiteral: """
      \(prefix)func _visorBuildObservationRecipe(
        into visitor: VISOR._ObservationRecipeVisitor
      ) {
        \(recipes)
      }
      """))
    return members
  }

}
