import SwiftSyntax

// MARK: - PreparedAccess

/// The macro checks the declaration. With extensions, the linter reports only
/// additional paths available from a whole-file view.
package struct PreparedAccess {
  package let reference: DeclReferenceExprSyntax
  package let message: String
  package let privateInsertion: TokenSyntax?

  package static func find(in view: StructDeclSyntax, extensions: [ExtensionDeclSyntax] = []) -> [PreparedAccess] {
    let members = ([view.memberBlock] + extensions.map(\.memberBlock)).flatMap(LazyMember.collect)
    // With no type information, a call to an overloaded name is ambiguous.
    let groups = Dictionary(grouping: members, by: \.name)
    let unique = members.filter { groups[$0.name]?.count == 1 && $0.name != "init" }
    var prepared: Set<String> = ["state", "bindings", "send", "viewModel", "body"]
    var throughExtension = Set<String>()
    var changed = true
    while changed {
      changed = false
      for member in unique {
        let names = member.references.map(\.baseName.text)
        guard names.contains(where: prepared.contains) else { continue }
        if prepared.insert(member.name).inserted { changed = true }
        if member.inExtension || names.contains(where: throughExtension.contains) {
          if throughExtension.insert(member.name).inserted { changed = true }
        }
      }
    }

    var findings = [PreparedAccess]()
    for member in members where member.name != "body" && (member.persistent || !member.isPrivate) {
      let relevant = extensions.isEmpty || member.inExtension ? prepared : throughExtension
      guard let reference = member.references.first(where: { relevant.contains($0.baseName.text) }) else { continue }
      let name = reference.baseName.text
      let message =
        switch member.name {
        case "init":
          "Initialisation runs before preparation. Use an input or move `\(name)` into the view body."
        case "toolbar":
          "The toolbar stays visible during preparation. Use status.state or status.send instead of `\(name)`."
        case "pendingContent", "failureContent":
          "`\(member.name)` runs without prepared state. Use an input or move `\(name)` into the view body."
        default:
          "`\(member.name)` uses prepared content through `\(name)`. Keep this helper private or pass its inputs explicitly."
        }
      findings.append(PreparedAccess(
        reference: reference,
        message: message,
        privateInsertion: member.persistent ? nil : member.accessInsertion,
      ))
    }
    return findings
  }
}

// MARK: - LazyMember

private struct LazyMember {
  let name: String
  let references: [DeclReferenceExprSyntax]
  let isPrivate: Bool
  let inExtension: Bool
  let accessInsertion: TokenSyntax?

  var persistent: Bool {
    ["init", "pendingContent", "failureContent", "toolbar"].contains(name)
  }

  static func collect(_ block: MemberBlockSyntax) -> [LazyMember] {
    let owner = block.parent?.as(ExtensionDeclSyntax.self)
    let privateByDefault = owner?.modifiers.contains { $0.name.text == "private" } == true
    var members = [LazyMember]()
    func record(
      _ name: String,
      _ modifiers: DeclModifierListSyntax,
      _ body: some SyntaxProtocol,
      _ parameters: FunctionParameterListSyntax? = nil,
      keyword: TokenSyntax? = nil,
    ) {
      guard !modifiers.contains(where: { ["static", "class"].contains($0.name.text) }) else { return }
      let level = modifiers.first {
        $0.detail == nil && ["private", "fileprivate", "internal", "package", "public"].contains($0.name.text)
      }
      let uses = LazyMemberReferences(viewMode: .sourceAccurate)
      for parameter in parameters ?? [] {
        uses.locals.insert((parameter.secondName ?? parameter.firstName).text)
      }
      uses.walk(body)
      members.append(LazyMember(
        name: name,
        references: uses.references,
        isPrivate: level.map { $0.name.text == "private" } ?? privateByDefault,
        inExtension: owner != nil,
        accessInsertion: modifiers.isEmpty ? keyword : nil,
      ))
    }
    for member in block.members {
      if let initialiser = member.decl.as(InitializerDeclSyntax.self), let body = initialiser.body {
        record("init", initialiser.modifiers, body, initialiser.signature.parameterClause.parameters)
      } else if let function = member.decl.as(FunctionDeclSyntax.self), let body = function.body {
        record(
          function.name.text,
          function.modifiers,
          body,
          function.signature.parameterClause.parameters,
          keyword: function.funcKeyword,
        )
      } else if let variable = member.decl.as(VariableDeclSyntax.self) {
        for binding in variable.bindings {
          guard
            let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text,
            let accessors = binding.accessorBlock
          else { continue }
          record(name, variable.modifiers, accessors, keyword: variable.bindingSpecifier)
        }
      }
    }
    return members
  }
}

// MARK: - LazyMemberReferences

/// Track only direct and self-qualified references. Prefer silence when
/// a parameter or local binding can refer to something else.
private final class LazyMemberReferences: SyntaxVisitor {

  // MARK: Internal

  var locals = Set<String>()

  var references: [DeclReferenceExprSyntax] {
    uses.filter { reference in
      if let member = reference.parent?.as(MemberAccessExprSyntax.self), member.declName.id == reference.id {
        return member.base?.trimmedDescription == "self"
      }
      return !locals.contains(reference.baseName.text)
    }
  }

  override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
    uses.append(node)
    return .skipChildren
  }

  override func visit(_ node: IdentifierPatternSyntax) -> SyntaxVisitorContinueKind {
    locals.insert(node.identifier.text)
    return .skipChildren
  }

  override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
    if let signature = node.signature {
      locals.formUnion(signature.parameterClause?.tokens(viewMode: .sourceAccurate).map(\.text) ?? [])
    }
    return .visitChildren
  }

  override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    locals.insert(node.name.text)
    return .skipChildren
  }

  override func visit(_: MemberBlockSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  // MARK: Private

  private var uses = [DeclReferenceExprSyntax]()
}
