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
          let parameter = function.signature.parameterClause.parameters.first, isToolbarStatus(parameter.type)
        {
          warn(
            Syntax(function.name),
            "misplaced-lazy-presentation",
            "Declare `private func toolbar(_ status: Status)` in `\(view.name.text)` so @LazyViewModel can mount the toolbar.",
          )
        } else if let property = member.decl.as(VariableDeclSyntax.self) {
          for binding in property.bindings {
            guard
              let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier,
              ["pendingContent", "failureContent"].contains(name.text)
            else { continue }
            warn(
              Syntax(name),
              "misplaced-lazy-presentation",
              "Move `\(name.text)` into `\(view.name.text)` so @LazyViewModel can include it in the mounted view.",
            )
          }
        }
      }
    }
    for finding in PreparedAccess.find(in: view, extensions: extensions) {
      report(Syntax(finding.reference), "early-lazy-access", finding.message)
    }

    func isToolbarStatus(_ type: TypeSyntax) -> Bool {
      if type.words == ["Status"] { return true }
      let path: [String]
      if let identifier = type.as(IdentifierTypeSyntax.self), identifier.genericArgumentClause?.arguments.count == 1 {
        path = [identifier.name.text]
      } else if let member = type.as(MemberTypeSyntax.self), member.genericArgumentClause?.arguments.count == 1 {
        path = member.baseType.words + [".", member.name.text]
      } else {
        return false
      }
      return types.matches(path, module: "VISOR", name: "LazyViewModelStatus")
    }
  }
}
