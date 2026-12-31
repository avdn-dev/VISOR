// Created by avdn-dev.

import Foundation
import Testing
@testable import VISORLintRules

struct SuppressionsAndCLITests {

  // MARK: Internal

  @Test
  func `Inline disable:next and disable:this suppress only the targeted rules on the targeted line`() {
    let source = """
      import VISOR
      import VISORTesting
      func exercise() async throws {
        // visor-lint:disable:next unretained-effect-owner - intentional preview helper
        LatestEffect().run { 42 }
        LatestEffect().run { 99 }
        try await observe(sut) { test in
          await test.perform { sut.handle(.save) } // visor-lint:disable:this discarded-action-completion - checks pending state
          await test.perform { sut.handle(.refresh) }
        }
      }
      """
    let findings = lint(source, includeIdioms: true)
    #expect(findings.map(\.rule) == ["unretained-effect-owner", "discarded-action-completion"])
    #expect(findings.map(\.line) == [6, 9])
  }

  @Test
  func `Stacked disable:next comments and comma-separated rule lists apply to the following code line`() {
    let source = """
      import VISOR
      final class Editor {
        let queue = SerialEffectQueue()
        func save() {
          // visor-lint:disable:next strong-effect-owner - first rule
          // visor-lint:disable:next effect-waits-for-itself - second rule
          queue.enqueue(for: self) { [self] in await self.queue.finish() } receive: { _, _ in }
        }
      }
      func load() {
        // visor-lint:disable:next unretained-effect-owner, invalid-effect-capacity - both suppressed
        SerialEffectQueue(capacity: 0).enqueue { 1 }
      }
      """
    #expect(lint(source, includeIdioms: true).isEmpty)
  }

  @Test
  func `Invalid or missing suppression rule IDs report invalid-suppression and ignore string literals`() {
    let source = """
      import VISOR
      let note = "// visor-lint:disable:next fake-rule"
      // visor-lint:disable:next
      // visor-lint:disable:next unknown-rule-id - typo
      // visor-lint:disable:this invalid-suppression
      let ok = 1
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == Array(repeating: "invalid-suppression", count: 3))
    #expect(findings.allSatisfy { $0.severity == .warning })
    #expect(findings.map(\.line) == [3, 4, 5])
  }

  @Test
  func `CLI options handle help, version, list-rules, strict mode, JSON format, and rule filters`() throws {
    let help = LintCommand.run(arguments: ["--idioms", "--help"])
    #expect(help.exitCode == 0)
    #expect(help.standardOutput.contains("--strict"))
    #expect(help.standardError.isEmpty)

    let version = LintCommand.run(arguments: ["--version"])
    #expect(version.exitCode == 0)
    #expect(version.standardOutput.contains("visor-lint"))

    let rulesJSON = LintCommand.run(arguments: ["--list-rules", "--format", "json"])
    #expect(rulesJSON.exitCode == 0)
    let ruleData = Data(rulesJSON.standardOutput.utf8)
    let decodedRules = try JSONDecoder().decode([RuleSummary].self, from: ruleData)
    #expect(decodedRules.count == LintRule.allCases.count)

    let unknownRule = LintCommand.run(arguments: ["--only", "does-not-exist", "."])
    #expect(unknownRule.exitCode == 2)
    #expect(unknownRule.standardError.contains("Unknown rule"))

    let workspace = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: workspace) }

    let warningFile = workspace.appendingPathComponent("Warn.swift")
    try """
      import VISOR
      let none = ActionCompletion.all([])
      """.write(to: warningFile, atomically: true, encoding: .utf8)

    let defaultResult = LintCommand.run(arguments: [warningFile.path])
    #expect(defaultResult.exitCode == 0)
    #expect(defaultResult.standardOutput.isEmpty)

    let idiomsNonStrict = LintCommand.run(arguments: ["--idioms", warningFile.path])
    #expect(idiomsNonStrict.exitCode == 0)
    #expect(idiomsNonStrict.standardOutput.contains("[redundant-action-completion]"))

    let idiomsStrict = LintCommand.run(arguments: ["--idioms", "--strict", warningFile.path])
    #expect(idiomsStrict.exitCode == 1)

    let onlyIdiomRule = LintCommand.run(arguments: ["--only", "redundant-action-completion", "--format=json", warningFile.path])
    #expect(onlyIdiomRule.exitCode == 0)
    let decodedFindings = try JSONDecoder().decode([DecodedFinding].self, from: Data(onlyIdiomRule.standardOutput.utf8))
    #expect(decodedFindings.map(\.rule) == ["redundant-action-completion"])

    let disabledRule = LintCommand.run(arguments: ["--idioms", "--disable", "redundant-action-completion", warningFile.path])
    #expect(disabledRule.exitCode == 0)
    #expect(disabledRule.standardOutput.isEmpty)
  }

  @Test
  func `CLI resolves symlinks, applies excludes, handles empty directories, and lints multiple files deterministically`() throws {
    let workspace = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: workspace) }

    let sources = workspace.appendingPathComponent("Sources")
    let derived = workspace.appendingPathComponent("DerivedData")
    let empty = workspace.appendingPathComponent("Empty")
    try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: derived, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)

    let fileA = sources.appendingPathComponent("A.swift")
    let fileB = sources.appendingPathComponent("B.swift")
    let generated = sources.appendingPathComponent("Mock.generated.swift")
    let derivedFile = derived.appendingPathComponent("Cached.swift")
    let violation = "import VISOR\nfunc run() { LatestEffect().run {} }\n"
    try violation.write(to: fileA, atomically: true, encoding: .utf8)
    try violation.write(to: fileB, atomically: true, encoding: .utf8)
    try violation.write(to: generated, atomically: true, encoding: .utf8)
    try violation.write(to: derivedFile, atomically: true, encoding: .utf8)

    let symlinkFile = workspace.appendingPathComponent("LinkA.swift")
    try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: fileA)

    let symlinkResult = LintCommand.run(arguments: [symlinkFile.path, fileA.path])
    #expect(symlinkResult.exitCode == 1)
    // Symlink and canonical target deduplicate to one finding.
    #expect(symlinkResult.standardOutput.split(separator: "\n").count == 1)

    let excludedResult = LintCommand.run(arguments: [
      "--exclude",
      "DerivedData",
      "--exclude",
      "*.generated.swift",
      "--format",
      "json",
      workspace.path,
    ])
    #expect(excludedResult.exitCode == 1)
    let decoded = try JSONDecoder().decode([DecodedFinding].self, from: Data(excludedResult.standardOutput.utf8))
    #expect(decoded.map { URL(fileURLWithPath: $0.path).lastPathComponent } == ["A.swift", "B.swift"])

    let emptyResult = LintCommand.run(arguments: [empty.path])
    #expect(emptyResult.exitCode == 0)
    #expect(emptyResult.standardOutput.isEmpty)

    let pathsFileResult = LintCommand.run(
      arguments: ["--paths-file", "-"],
      standardInput: { "\(fileB.path)\n\(fileA.path)\n" },
    )
    #expect(pathsFileResult.exitCode == 1)
    let lines = pathsFileResult.standardOutput.split(separator: "\n").map(String.init)
    #expect(lines.count == 2)
    #expect(lines[0].contains("A.swift"))
    #expect(lines[1].contains("B.swift"))

    let nonUTF8 = workspace.appendingPathComponent("Broken.swift")
    try Data([0xFF, 0xFE, 0x80]).write(to: nonUTF8)
    let resilientResult = LintCommand.run(arguments: [fileA.path, nonUTF8.path])
    #expect(resilientResult.exitCode == 2)
    #expect(resilientResult.standardOutput.contains("A.swift"))
    #expect(resilientResult.standardError.contains("Broken.swift"))
  }

  // MARK: Private

  private struct RuleSummary: Decodable {
    let id: String
    let severity: String
    let mode: String
  }

  private struct DecodedFinding: Decodable {
    let path: String
    let line: Int
    let column: Int
    let severity: String
    let rule: String
    let message: String
  }

  private func makeTempDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("visor-lint-cli-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }
}
