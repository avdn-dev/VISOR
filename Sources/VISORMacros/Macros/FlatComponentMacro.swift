import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros
import VISORComponentSyntax
import VISORMacroSupport

// MARK: - LazyViewModelMacro + MemberAttributeMacro, ExtensionMacro

extension LazyViewModelMacro: MemberAttributeMacro, ExtensionMacro {
  public static func expansion(
    of node: AttributeSyntax,
    attachedTo declaration: some DeclGroupSyntax,
    providingAttributesFor member: some DeclSyntaxProtocol,
    in context: some MacroExpansionContext,
  ) throws -> [AttributeSyntax] {
    if
      let property = member.as(VariableDeclSyntax.self),
      property.bindings.first?.pattern.trimmedDescription == "body",
      FlatComponentDeclaration(node, declaration) != nil
    {
      var attributes = [AttributeSyntax]()
      if !property.attributes.contains(where: { $0.trimmedDescription.hasSuffix("ViewBuilder") }) {
        attributes.append("@SwiftUI.ViewBuilder")
      }
      // Swift already diagnoses incomplete syntax. Expanding it would parse the same mistake twice.
      if !property.hasError, !FlatComponentDeclaration.isPrivate(property), FlatComponentDeclaration.supportsGuard(property) {
        if
          let accessors = property.bindings.first?.accessorBlock,
          case .getter(let statements) = accessors.accessors,
          let first = statements.first,
          let position = context.location(of: first, at: .afterLeadingTrivia, filePathMode: .filePath)
        {
          attributes.append(
            "@VISOR._PreparedViewBody(file: \(position.file), line: \(position.line), column: \(position.column))"
          )
        } else {
          attributes.append("@VISOR._PreparedViewBody()")
        }
      }
      return attributes
    }
    if
      let method = member.as(FunctionDeclSyntax.self), method.name.text == "toolbar",
      !method.attributes.contains(where: { $0.trimmedDescription.hasSuffix("ToolbarContentBuilder") }),
      FlatComponentDeclaration(node, declaration) != nil
    {
      return ["@SwiftUI.ToolbarContentBuilder"]
    }
    return []
  }

  public static func expansion(
    of node: AttributeSyntax,
    attachedTo declaration: some DeclGroupSyntax,
    providingExtensionsOf type: some TypeSyntaxProtocol,
    conformingTo _: [TypeSyntax],
    in _: some MacroExpansionContext,
  ) throws -> [ExtensionDeclSyntax] {
    guard let component = FlatComponentDeclaration(node, declaration) else { return [] }
    if let conformance = component.viewConformance {
      if conformance.isMainActor {
        return [try ExtensionDeclSyntax("extension \(type): @MainActor VISOR._FlatComponent {}")]
      }
      return [try ExtensionDeclSyntax("extension \(type): VISOR._FlatComponent {}")]
    }
    return [try ExtensionDeclSyntax("extension \(type): @MainActor SwiftUI.View, @MainActor VISOR._FlatComponent {}")]
  }
}

// MARK: - FlatComponentDeclaration

extension FlatComponentDeclaration {

  // MARK: Internal

  static func isPrivate(_ body: VariableDeclSyntax) -> Bool {
    body.modifiers.contains { $0.name.text == "private" && $0.detail == nil }
  }

  static func supportsGuard(_ body: VariableDeclSyntax) -> Bool {
    guard
      let binding = body.bindings.first,
      let accessors = binding.accessorBlock,
      case .getter = accessors.accessors,
      let result = binding.typeAnnotation?.type.as(SomeOrAnyTypeSyntax.self)
    else { return false }
    return result.someOrAnySpecifier.text == "some"
  }

  func members(in context: some MacroExpansionContext) -> [DeclSyntax] {
    func reject(_ node: some SyntaxProtocol, _ message: String, makePrivateAt token: TokenSyntax? = nil) {
      var fixes = [FixIt]()
      if let token {
        let start = token.positionAfterSkippingLeadingTrivia
        fixes.append(FixIt(
          message: MarkPrivate(),
          changes: [.replaceText(range: start..<start, with: "private ", in: Syntax(view))],
        ))
      }
      context.diagnose(Diagnostic(node: node, message: ComponentDiagnostic(message: message), fixIts: fixes))
    }
    if !Self.isPrivate(body), !Self.supportsGuard(body), let binding = body.bindings.first {
      reject(
        binding.pattern,
        "Use var body: some View { … } without an explicit get block, or make the prepared body private.",
      )
    }
    for access in PreparedAccess.find(in: view) {
      reject(access.reference, access.message, makePrivateAt: access.privateInsertion)
    }
    let toolbar = view.firstMemberName(in: ["toolbar"])
    let mountToolbar = toolbar != nil && hasValidToolbar
    if let toolbar, !mountToolbar {
      reject(toolbar, "Declare persistent controls as private func toolbar(_ status: Status) -> some ToolbarContent.")
    }
    let level = accessLevel(of: view)
    let access = ["public", "package"].contains(level) ? level + " " : ""
    func placeholder(_ name: String) -> String? {
      for member in view.memberBlock.members {
        guard
          let property = member.decl.as(VariableDeclSyntax.self),
          property.bindings.contains(where: { $0.pattern.trimmedDescription == name })
        else { continue }
        return property.modifiers.contains { $0.name.text == "static" } ? "Self.\(name)" : name
      }
      if let misplaced = view.firstMemberName(in: [name]) {
        reject(misplaced, "Declare \(name) as a view property, for example var \(name): some View { … }.")
      }
      return nil
    }
    let pending = placeholder("pendingContent") ?? "SwiftUI.Color.clear"
    let failure = placeholder("failureContent") ??
      #"SwiftUI.ContentUnavailableView("Unable to Load", systemImage: "exclamationmark.triangle", description: SwiftUI.Text("This screen could not be prepared."))"#
    let controls = mountToolbar
      ? """
        .toolbar {
          self.toolbar(Status(
            state: self._visorPresentation._visorState(observationPolicy: \(policy), scenePhase: self._visorScenePhase),
            send: self._visorPresentation._visorActionSender
          ))
        }
        """
      : ""
    let childView = viewConformance?.isQualified == false ? "View" : "SwiftUI.View"
    var result: [DeclSyntax] = [
      "\(raw: access)typealias Body = VISOR._FlatHost<Self>",
      "@VISOR._LazyViewModelState private var _visorPresentation: VISOR._LazyViewModelPresentation<\(raw: model)>",
      "@VISOR._PreparedSlot<\(raw: model)> private var _visorInputs",
      "private var viewModel: \(raw: model) { _visorInputs.viewModel }",
      "private var state: \(raw: model).State { _visorInputs.state }",
      "private var bindings: VISOR.ViewModelBindings<\(raw: model)> { _visorInputs.bindings }",
      "private var send: VISOR.ViewModelActionSender<\(raw: model)> { _visorInputs.send }",
      """
      \(raw: access)func _visorMount() -> some SwiftUI.View {
        VISOR._visorLazyViewModelContent(
          presentation: _visorPresentation,
          observationPolicy: \(raw: policy),
          pending: { \(raw: pending) },
          failure: { \(raw: failure) }
        ) { model, bindings in
          var prepared = self
          prepared._visorInputs = (model, model.state, bindings, _visorPresentation._visorActionSender)
          return _VisorPrepared(component: prepared)
        }
        \(raw: controls)
      }
      """,
      """
      private struct _VisorPrepared: \(raw: childView) {
        let component: \(view.name.trimmed)

        var body: some SwiftUI.View {
          component.body
        }
      }
      """,
    ]
    if toolbar != nil {
      // Keep the parameter type available while the developer corrects the signature.
      let visibility = mountToolbar ? "private " : ""
      result.append("\(raw: visibility)typealias Status = VISOR.LazyViewModelStatus<\(raw: model)>")
    }
    if mountToolbar {
      result.append("@SwiftUI.Environment(\\.scenePhase) private var _visorScenePhase")
    }
    return result
  }

  // MARK: Fileprivate

  fileprivate var viewConformance: (isQualified: Bool, isMainActor: Bool)? {
    guard let inherited = view.inheritanceClause?.inheritedTypes else { return nil }
    for entry in inherited {
      let attributed = entry.type.as(AttributedTypeSyntax.self)
      let base = attributed?.baseType ?? entry.type
      let qualified = base.as(MemberTypeSyntax.self)?.name.text == "View"
      guard qualified || base.as(IdentifierTypeSyntax.self)?.name.text == "View" else { continue }
      let isolated = attributed?.attributes.contains {
        $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription.split(separator: ".").last == "MainActor"
      } == true
      return (qualified, isolated)
    }
    return nil
  }

  // MARK: Private

  private var hasValidToolbar: Bool {
    let methods = view.memberBlock.members.compactMap { $0.decl.as(FunctionDeclSyntax.self) }
      .filter { $0.name.text == "toolbar" }
    guard
      methods.count == 1, let method = methods.first,
      method.modifiers.contains(where: { $0.name.text == "private" }),
      !method.modifiers.contains(where: { ["static", "mutating"].contains($0.name.text) }),
      method.signature.effectSpecifiers == nil,
      method.signature.parameterClause.parameters.count == 1,
      let parameter = method.signature.parameterClause.parameters.first
    else { return false }
    return parameter.firstName.text == "_" && parameter.type.trimmedDescription == "Status"
  }
}

// MARK: - PreparedViewBodyMacro

public struct PreparedViewBodyMacro: BodyMacro {
  public static var formatMode: FormatMode {
    .disabled
  }

  public static func expansion(
    of node: AttributeSyntax,
    providingBodyFor declaration: some DeclSyntaxProtocol & WithOptionalCodeBlockSyntax,
    in _: some MacroExpansionContext,
  ) throws -> [CodeBlockItemSyntax] {
    guard let body = declaration.body else { return [] }
    var source = body.statements.description
    if case .argumentList(let arguments) = node.arguments, arguments.count == 3 {
      let values = arguments.map { $0.expression.trimmedDescription }
      let column = Int(values[2]) ?? 1
      let padding = String(repeating: " ", count: max(1, min(4096, column)) - 1)
      source = """
        #sourceLocation(file: \(values[0]), line: \(values[1]))
        \(padding)\(body.statements.trimmedDescription)
        #sourceLocation()
        """
    }
    // Keep local declarations inside the builder closure and evaluate the source once.
    let result = """
      VISOR._ComponentBody(__visorInputs, or: self) {
      \(source)
      }
      """
    return [CodeBlockItemSyntax(stringLiteral: result)]
  }
}

// MARK: - ComponentDiagnostic

private struct ComponentDiagnostic: DiagnosticMessage {
  let message: String

  var diagnosticID: MessageID {
    MessageID(domain: "VISOR", id: "flatComponent")
  }

  var severity: DiagnosticSeverity {
    .error
  }
}

// MARK: - MarkPrivate

private struct MarkPrivate: FixItMessage {
  var message: String {
    "Make the prepared member private"
  }

  var fixItID: MessageID {
    MessageID(domain: "VISOR", id: "privatePreparedMember")
  }
}
