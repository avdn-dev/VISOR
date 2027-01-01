import SwiftCompilerPlugin
import SwiftSyntaxMacros

// MARK: - VISORTestDoublesPlugin

@main
struct VISORTestDoublesPlugin: CompilerPlugin {
  let providingMacros: [Macro.Type] = [
    DefaultValueMacro.self,
    GenerateTestDoublesStubMacro.self,
    GenerateTestDoublesSpyMacro.self,
  ]
}
