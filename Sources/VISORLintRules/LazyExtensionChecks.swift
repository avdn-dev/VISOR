// Created by avdn-dev.

import SwiftSyntax
import VISORComponentSyntax

extension UsageVisitor {
  /// The macro checks the declaration itself. Only diagnose dependencies
  /// involving an extension in this file, in either direction.
  func checkLazyExtensions(of view: StructDeclSyntax) {
    guard
      view.nearest(MemberBlockSyntax.self) == nil,
      let file = view.root.as(SourceFileSyntax.self)
    else { return }
    let extensions = file.statements.compactMap { $0.item.as(ExtensionDeclSyntax.self) }
      .filter { $0.extendedType.words == [view.name.text] }
    guard !extensions.isEmpty else { return }

    for declaration in extensions {
      checkLazyMembers(declaration.memberBlock)
      for member in declaration.memberBlock.members {
        if
          let function = member.decl.as(FunctionDeclSyntax.self),
          function.name.text == "toolbar", function.signature.parameterClause.parameters.count == 1,
          function.signature.parameterClause.parameters.first?.type.trimmedDescription == "Status"
        {
          misplaced(function.name)
        } else if let property = member.decl.as(VariableDeclSyntax.self) {
          for binding in property.bindings {
            guard
              let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier,
              ["pendingContent", "failureContent"].contains(name.text),
              binding.accessorBlock != nil, binding.typeAnnotation?.type.words.last == "View"
            else { continue }
            misplaced(name)
          }
        }
      }
    }
    for finding in PreparedAccess.find(in: view, extensions: extensions) {
      report(Syntax(finding.reference), "early-lazy-access", finding.message)
    }

    func misplaced(_ name: TokenSyntax) {
      warn(
        Syntax(name),
        "misplaced-lazy-presentation",
        "Move `\(name.text)` into `\(view.name.text)` so @LazyViewModel can include it in the mounted view.",
      )
    }
  }
}
