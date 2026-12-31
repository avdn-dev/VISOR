// Created by avdn-dev.

import Foundation
import VISORLintRules

// MARK: - VISORLint

@main
struct VISORLint {
  static func main() {
    let result = LintCommand.run(arguments: Array(CommandLine.arguments.dropFirst()))
    if !result.standardOutput.isEmpty {
      FileHandle.standardOutput.write(Data(result.standardOutput.utf8))
    }
    if !result.standardError.isEmpty {
      FileHandle.standardError.write(Data(result.standardError.utf8))
    }
    if result.exitCode != 0 {
      exit(result.exitCode)
    }
  }
}
