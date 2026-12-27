import SwiftSyntax

extension StructDeclSyntax {
  var hasContentProperty: Bool {
    hasMemberNamed("content")
  }

}

extension DeclGroupSyntax {
  func hasMemberNamed(_ name: String) -> Bool {
    firstMemberName(in: [name]) != nil
  }

  func firstMemberName(in names: Set<String>) -> TokenSyntax? {
    for member in memberBlock.members {
      if let variable = member.decl.as(VariableDeclSyntax.self) {
        for binding in variable.bindings {
          if let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier, names.contains(name.text) {
            return name
          }
        }
      } else if let declaration = member.decl.asProtocol(NamedDeclSyntax.self), names.contains(declaration.name.text) {
        return declaration.name
      }
    }
    return nil
  }
}

// MARK: - ClassAnalysis

/// The class-level facts needed by the ViewModel macro.
struct ClassAnalysis {

  // MARK: Lifecycle

  init(_ declaration: ClassDeclSyntax) {
    for member in declaration.memberBlock.members {
      if
        let enumDeclaration = member.decl.as(EnumDeclSyntax.self),
        enumDeclaration.name.text == "Action"
      {
        hasActionEnum = true
        continue
      }

      guard
        let function = member.decl.as(FunctionDeclSyntax.self),
        function.name.text == "handle"
      else {
        continue
      }
      let parameters = function.signature.parameterClause.parameters
      guard
        parameters.count == 1,
        let parameter = parameters.first,
        parameter.type.trimmedDescription == "Action"
      else {
        continue
      }
      if parameter.firstName.text == "_" {
        hasHandleMethod = true
      } else {
        handleHasWrongLabel = true
      }
    }
  }

  // MARK: Internal

  var hasActionEnum = false
  var hasHandleMethod = false
  var handleHasWrongLabel = false

}
