import SwiftSyntax

func makeProtocolExtension(
  for type: some TypeSyntaxProtocol,
  conformingTo protocolName: String,
) -> ExtensionDeclSyntax {
  let extensionDecl: DeclSyntax = """
    extension \(type.trimmed): @MainActor \(raw: protocolName) {}
    """
  return extensionDecl.cast(ExtensionDeclSyntax.self)
}
