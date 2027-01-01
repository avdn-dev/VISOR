import SwiftCompilerPlugin
import SwiftSyntaxMacros

// MARK: - VISORObservationPlugin

@main
struct VISORObservationPlugin: CompilerPlugin {
  let providingMacros: [Macro.Type] = [
    ObservationStateMacro.self,
    ObservationStateRequirementMacro.self,
    ObservationStateRequirementsMacro.self,
  ]
}
