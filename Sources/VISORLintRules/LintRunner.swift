// Created by avdn-dev.

import Dispatch
import Foundation
import os

// MARK: - LintOutputFormat

public enum LintOutputFormat: String, Sendable, Equatable {
  case text
  case json
}

// MARK: - LintCommandResult

public struct LintCommandResult: Sendable, Equatable {
  public let exitCode: Int32
  public let standardOutput: String
  public let standardError: String
}

// MARK: - LintCommand

public enum LintCommand {

  // MARK: Public

  public static let version = "14.1.0"

  public static func run(
    arguments: [String],
    standardInput: (() -> String)? = nil,
  ) -> LintCommandResult {
    let parsed: ParsedOptions
    do {
      parsed = try parseOptions(arguments, standardInput: standardInput)
    } catch {
      return LintCommandResult(
        exitCode: 2,
        standardOutput: "",
        standardError: "visor-lint: \(error.localizedDescription)\n",
      )
    }

    if parsed.showHelp {
      return LintCommandResult(exitCode: 0, standardOutput: usageText, standardError: "")
    }
    if parsed.showVersion {
      return LintCommandResult(
        exitCode: 0,
        standardOutput: "visor-lint \(version) (\(LintRule.allCases.count) rules)\n",
        standardError: "",
      )
    }
    if parsed.listRules {
      return LintCommandResult(
        exitCode: 0,
        standardOutput: formatRuleList(format: parsed.format),
        standardError: "",
      )
    }

    let discovery: DiscoveryResult
    do {
      discovery = try discoverSourceFiles(at: parsed.paths, excludePatterns: parsed.excludePatterns)
    } catch {
      return LintCommandResult(
        exitCode: 2,
        standardOutput: "",
        standardError: "visor-lint: \(error.localizedDescription)\n",
      )
    }

    let execution = executeLint(files: discovery.files, configuration: parsed.configuration)
    let allErrors = discovery.readErrors + execution.readErrors
    let stderr = allErrors.map { "visor-lint: \($0)\n" }.joined()
    let stdout = formatFindings(execution.findings, format: parsed.format)

    if !allErrors.isEmpty {
      return LintCommandResult(exitCode: 2, standardOutput: stdout, standardError: stderr)
    }
    let hasFailure = execution.findings.contains { finding in
      finding.severity == .error || (parsed.strict && finding.severity == .warning)
    }
    return LintCommandResult(exitCode: hasFailure ? 1 : 0, standardOutput: stdout, standardError: stderr)
  }

  // MARK: Private

  private struct ParsedOptions {
    var showHelp = false
    var showVersion = false
    var listRules = false
    var strict = false
    var format = LintOutputFormat.text
    var configuration = LintConfiguration()
    var excludePatterns = [String]()
    var paths = [String]()
  }

  private struct DiscoveryResult {
    let files: [URL]
    let readErrors: [String]
  }

  private struct RuleDescriptor: Encodable {
    let id: String
    let severity: String
    let mode: String
  }

  private struct FileLintOutcome: Sendable {
    let findings: [LintFinding]
    let error: String?
  }

  private static let usageText = [
    "Usage: visor-lint [options] [--] <Swift file or directory> ...",
    "",
    "Options:",
    "  --idioms                     Enable additional idiom suggestions",
    "  --strict, --warnings-as-errors",
    "                               Exit with status 1 on warnings as well as errors",
    "  --format <text|json>         Output format (default: text)",
    "  --exclude <pattern>          Skip paths matching a glob or path segment (repeatable)",
    "  --only <rule[,rule...]>      Run only the specified rule IDs (repeatable)",
    "  --disable <rule[,rule...]>   Disable the specified rule IDs (repeatable)",
    "  --paths-file <file|->        Read newline-separated paths from a file or stdin",
    "  --list-rules                 Print all available rule IDs and exit",
    "  --version                    Print version information and exit",
    "  -h, --help                   Show this help message and exit",
  ].joined(separator: "\n") + "\n"

  private static func parseOptions(
    _ arguments: [String],
    standardInput: (() -> String)?,
  ) throws -> ParsedOptions {
    var options = ParsedOptions()
    var includeIdioms = false
    var onlyRules = Set<LintRule>()
    var disabledRules = Set<LintRule>()
    var pathsFileSpecified = false
    var endOfOptions = false
    var index = 0

    func takeValue(for flag: String, inlineValue: String?) throws -> String {
      if let inlineValue {
        return inlineValue
      }
      index += 1
      guard index < arguments.count else {
        throw CommandInputError("Missing value for '\(flag)'.")
      }
      return arguments[index]
    }

    while index < arguments.count {
      let arg = arguments[index]
      if endOfOptions || !arg.hasPrefix("-") || arg == "-" {
        options.paths.append(arg)
        index += 1
        continue
      }
      if arg == "--" {
        endOfOptions = true
        index += 1
        continue
      }

      let flag = arg.firstIndex(of: "=").map { String(arg[..<$0]) } ?? arg
      let inlineValue = arg.firstIndex(of: "=").map { String(arg[arg.index(after: $0)...]) }

      switch flag {
      case "-h", "--help":
        guard inlineValue == nil else {
          throw CommandInputError("Option '\(flag)' does not take a value.")
        }
        options.showHelp = true

      case "--version":
        guard inlineValue == nil else {
          throw CommandInputError("Option '\(flag)' does not take a value.")
        }
        options.showVersion = true

      case "--list-rules":
        guard inlineValue == nil else {
          throw CommandInputError("Option '\(flag)' does not take a value.")
        }
        options.listRules = true

      case "--idioms":
        guard inlineValue == nil else {
          throw CommandInputError("Option '\(flag)' does not take a value.")
        }
        includeIdioms = true

      case "--strict", "--warnings-as-errors":
        guard inlineValue == nil else {
          throw CommandInputError("Option '\(flag)' does not take a value.")
        }
        options.strict = true

      case "--format":
        let raw = try takeValue(for: flag, inlineValue: inlineValue)
        guard let parsedFormat = LintOutputFormat(rawValue: raw) else {
          throw CommandInputError("Unsupported format '\(raw)'. Expected 'text' or 'json'.")
        }
        options.format = parsedFormat

      case "--exclude":
        let pattern = try takeValue(for: flag, inlineValue: inlineValue)
        guard !pattern.isEmpty else {
          throw CommandInputError("Exclude pattern must not be empty.")
        }
        options.excludePatterns.append(pattern)

      case "--only":
        let raw = try takeValue(for: flag, inlineValue: inlineValue)
        onlyRules.formUnion(try parseRuleList(raw, flag: flag))

      case "--disable":
        let raw = try takeValue(for: flag, inlineValue: inlineValue)
        disabledRules.formUnion(try parseRuleList(raw, flag: flag))

      case "--paths-file":
        let filePath = try takeValue(for: flag, inlineValue: inlineValue)
        pathsFileSpecified = true
        let content = try readPathsContent(from: filePath, standardInput: standardInput)
        let listed = content
          .split(whereSeparator: \.isNewline)
          .map { String($0).trimmingCharacters(in: .whitespaces) }
          .filter { !$0.isEmpty }
        options.paths.append(contentsOf: listed)

      default:
        throw CommandInputError("Unknown option '\(flag)'. Use --help for usage.")
      }
      index += 1
    }

    options.configuration = LintConfiguration(
      includeIdioms: includeIdioms,
      enabledRules: onlyRules.isEmpty ? nil : onlyRules,
      disabledRules: disabledRules,
    )

    if !options.showHelp, !options.showVersion, !options.listRules, options.paths.isEmpty, !pathsFileSpecified {
      throw CommandInputError("Supply at least one Swift file or directory.")
    }
    return options
  }

  private static func readPathsContent(
    from filePath: String,
    standardInput: (() -> String)?,
  ) throws -> String {
    guard filePath == "-" else {
      return try String(contentsOfFile: filePath, encoding: .utf8)
    }
    if let standardInput {
      return standardInput()
    }
    let data = FileHandle.standardInput.readDataToEndOfFile()
    guard let decoded = String(data: data, encoding: .utf8) else {
      throw CommandInputError("Standard input is not valid UTF-8.")
    }
    return decoded
  }

  private static func parseRuleList(_ raw: String, flag: String) throws -> [LintRule] {
    let ids = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    guard !ids.isEmpty else {
      throw CommandInputError("Supply at least one rule ID for '\(flag)'.")
    }
    return try ids.map { id in
      guard let rule = LintRule(rawValue: id) else {
        throw CommandInputError("Unknown rule '\(id)' for '\(flag)'. Use --list-rules to see available rules.")
      }
      return rule
    }
  }

  private static func discoverSourceFiles(
    at paths: [String],
    excludePatterns: [String],
  ) throws -> DiscoveryResult {
    let manager = FileManager.default
    var canonicalToURL = [String: URL]()
    var readErrors = [String]()

    for path in paths {
      let inputURL = URL(fileURLWithPath: path).standardizedFileURL
      let resolvedURL = inputURL.resolvingSymlinksInPath().standardizedFileURL
      guard manager.fileExists(atPath: resolvedURL.path) else {
        throw CommandInputError("Path does not exist: \(path)")
      }
      let values = try resolvedURL.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
      if values.isDirectory == true {
        if isExcluded(path: inputURL.path, patterns: excludePatterns) {
          continue
        }
        var visitedDirectories = Set<String>()
        collectDirectory(
          resolvedURL,
          manager: manager,
          excludePatterns: excludePatterns,
          visitedDirectories: &visitedDirectories,
          canonicalToURL: &canonicalToURL,
          readErrors: &readErrors,
        )
      } else if values.isRegularFile == true, resolvedURL.pathExtension == "swift" {
        if
          !isExcluded(path: inputURL.path, patterns: excludePatterns),
          !isExcluded(path: resolvedURL.path, patterns: excludePatterns)
        {
          let isSymlink = inputURL.path != resolvedURL.path
          if !isSymlink || canonicalToURL[resolvedURL.path] == nil {
            canonicalToURL[resolvedURL.path] = isSymlink ? resolvedURL : inputURL
          }
        }
      } else {
        throw CommandInputError("Expected a Swift file or directory at \(path)")
      }
    }

    let sortedFiles = canonicalToURL.values.sorted { $0.path < $1.path }
    return DiscoveryResult(files: sortedFiles, readErrors: readErrors)
  }

  private static func collectDirectory(
    _ directory: URL,
    manager: FileManager,
    excludePatterns: [String],
    visitedDirectories: inout Set<String>,
    canonicalToURL: inout [String: URL],
    readErrors: inout [String],
  ) {
    let canonicalDir = directory.resolvingSymlinksInPath().standardizedFileURL.path
    guard visitedDirectories.insert(canonicalDir).inserted else { return }

    let entries: [URL]
    do {
      entries = try manager.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
        options: [.skipsHiddenFiles],
      )
    } catch {
      readErrors.append("Could not read directory '\(directory.path)': \(error.localizedDescription)")
      return
    }

    for entry in entries.sorted(by: { $0.path < $1.path }) {
      let name = entry.lastPathComponent
      if isSkippedBundle(name) || isExcluded(path: entry.path, patterns: excludePatterns) {
        continue
      }
      let resolved = entry.resolvingSymlinksInPath().standardizedFileURL
      let values: URLResourceValues
      do {
        values = try resolved.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
      } catch {
        readErrors.append("Could not inspect '\(entry.path)': \(error.localizedDescription)")
        continue
      }
      if values.isDirectory == true {
        if !isExcluded(path: resolved.path, patterns: excludePatterns) {
          collectDirectory(
            resolved,
            manager: manager,
            excludePatterns: excludePatterns,
            visitedDirectories: &visitedDirectories,
            canonicalToURL: &canonicalToURL,
            readErrors: &readErrors,
          )
        }
      } else if values.isRegularFile == true, resolved.pathExtension == "swift" {
        if !isExcluded(path: resolved.path, patterns: excludePatterns) {
          let isSymlink = entry.standardizedFileURL.path != resolved.path
          if !isSymlink || canonicalToURL[resolved.path] == nil {
            canonicalToURL[resolved.path] = isSymlink ? resolved : entry.standardizedFileURL
          }
        }
      }
    }
  }

  private static func isSkippedBundle(_ name: String) -> Bool {
    let suffixes = [".xcodeproj", ".xcworkspace", ".playground", ".framework", ".xcframework", ".bundle", ".app"]
    return suffixes.contains { name.hasSuffix($0) }
  }

  private static func isExcluded(path: String, patterns: [String]) -> Bool {
    guard !patterns.isEmpty else { return false }
    let components = path.split(separator: "/").map(String.init)
    let fileName = components.last ?? path
    for pattern in patterns {
      let cleaned = pattern.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      if cleaned.isEmpty { continue }
      if cleaned.contains("*") || cleaned.contains("?") {
        if matchesGlob(cleaned, path: path) || (!cleaned.contains("/") && matchesGlob(cleaned, path: fileName)) {
          return true
        }
      } else if cleaned.contains("/") {
        if path.hasSuffix("/\(cleaned)") || path.contains("/\(cleaned)/") || path == cleaned {
          return true
        }
      } else if components.contains(cleaned) {
        return true
      }
    }
    return false
  }

  private static func matchesGlob(_ pattern: String, path: String) -> Bool {
    var regex = "^"
    var index = pattern.startIndex
    while index < pattern.endIndex {
      let character = pattern[index]
      if character == "*" {
        let next = pattern.index(after: index)
        if next < pattern.endIndex, pattern[next] == "*" {
          let afterStars = pattern.index(after: next)
          if afterStars < pattern.endIndex, pattern[afterStars] == "/" {
            regex += "(?:.*/)?"
            index = pattern.index(after: afterStars)
            continue
          }
          regex += ".*"
          index = afterStars
          continue
        }
        regex += "[^/]*"
      } else if character == "?" {
        regex += "[^/]"
      } else {
        regex += NSRegularExpression.escapedPattern(for: String(character))
      }
      index = pattern.index(after: index)
    }
    regex += "$"
    let anchored = pattern.hasPrefix("/") || pattern.hasPrefix("**") ? regex : "(?:^|.*/)" + String(regex.dropFirst())
    return path.range(of: anchored, options: .regularExpression) != nil
  }

  private static func executeLint(
    files: [URL],
    configuration: LintConfiguration,
  ) -> (findings: [LintFinding], readErrors: [String]) {
    guard !files.isEmpty else { return ([], []) }
    if files.count == 1, let file = files.first {
      let outcome = lintFile(file, configuration: configuration)
      return (outcome.findings, outcome.error.map { [$0] } ?? [])
    }

    let storage = OSAllocatedUnfairLock(initialState: [FileLintOutcome?](repeating: nil, count: files.count))
    DispatchQueue.concurrentPerform(iterations: files.count) { index in
      let outcome = lintFile(files[index], configuration: configuration)
      storage.withLock { $0[index] = outcome }
    }

    let outcomes = storage.withLock { $0.compactMap(\.self) }
    var allFindings = [LintFinding]()
    var readErrors = [String]()
    for outcome in outcomes {
      allFindings.append(contentsOf: outcome.findings)
      if let error = outcome.error {
        readErrors.append(error)
      }
    }
    allFindings.sort { ($0.path, $0.line, $0.column, $0.rule) < ($1.path, $1.line, $1.column, $1.rule) }
    return (allFindings, readErrors)
  }

  private static func lintFile(_ file: URL, configuration: LintConfiguration) -> FileLintOutcome {
    do {
      let source = try String(contentsOf: file, encoding: .utf8)
      return FileLintOutcome(
        findings: lint(source, path: file.path, configuration: configuration),
        error: nil,
      )
    } catch {
      return FileLintOutcome(
        findings: [],
        error: "Could not read '\(file.path)': \(error.localizedDescription)",
      )
    }
  }

  private static func formatFindings(_ findings: [LintFinding], format: LintOutputFormat) -> String {
    switch format {
    case .text:
      findings.map { finding in
        "\(finding.path):\(finding.line):\(finding.column): \(finding.severity.rawValue): \(finding.message) [\(finding.rule)]\n"
      }.joined()

    case .json:
      encodeJSON(findings)
    }
  }

  private static func formatRuleList(format: LintOutputFormat) -> String {
    let descriptors = LintRule.allCases.map { rule in
      RuleDescriptor(
        id: rule.id,
        severity: rule.defaultSeverity.rawValue,
        mode: rule.requiresIdioms ? "idioms" : "default",
      )
    }
    return switch format {
    case .text:
      descriptors.map { "\($0.id)\t\($0.severity)\t\($0.mode)\n" }.joined()

    case .json:
      encodeJSON(descriptors)
    }
  }

  private static func encodeJSON(_ value: some Encodable) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    do {
      let data = try encoder.encode(value)
      return String(decoding: data, as: UTF8.self) + "\n"
    } catch {
      return "[]\n"
    }
  }
}

// MARK: - CommandInputError

private struct CommandInputError: LocalizedError {
  init(_ message: String) {
    errorDescription = message
  }

  let errorDescription: String?
}
