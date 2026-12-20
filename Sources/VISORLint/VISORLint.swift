// Created by avdn-dev.

import Foundation
import VISORLintRules

// MARK: - VISORLint

@main
struct VISORLint {

  // MARK: Internal

  static func main() {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments == ["--help"] || arguments == ["-h"] {
      FileHandle.standardOutput
        .write(Data("Usage: visor-lint [--idioms] <Swift file or directory> ...\n".utf8))
      return
    }
    let includeIdioms = arguments.contains("--idioms")
    let paths = arguments.filter { $0 != "--idioms" }
    if let option = paths.first(where: { $0.hasPrefix("-") }) {
      fail("Unknown option '\(option)'. Use --help for usage.")
    }
    guard !paths.isEmpty else {
      fail("Supply at least one Swift file or directory.")
    }
    do {
      let files = try sourceFiles(at: paths)
      var foundViolation = false
      for file in files {
        let source = try String(contentsOf: file, encoding: .utf8)
        for finding in lint(source, path: file.path, includeIdioms: includeIdioms) {
          let diagnostic = "\(file.path):\(finding.line):\(finding.column): \(finding.severity.rawValue): \(finding.message) [\(finding.rule)]\n"
          FileHandle.standardOutput.write(Data(diagnostic.utf8))
          if finding.severity == .error { foundViolation = true }
        }
      }
      if foundViolation { exit(1) }
    } catch {
      fail(error.localizedDescription)
    }
  }

  // MARK: Private

  private static func sourceFiles(at paths: [String]) throws -> [URL] {
    let manager = FileManager.default
    var files = Set<URL>()
    for path in paths {
      let url = URL(fileURLWithPath: path).standardizedFileURL
      let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
      if values.isDirectory == true {
        var traversalError: Error?
        let enumerator = manager.enumerator(
          at: url,
          includingPropertiesForKeys: [.isRegularFileKey],
          options: [.skipsHiddenFiles, .skipsPackageDescendants],
          errorHandler: { _, error in
            traversalError = error
            return false
          },
        )
        while let entry = enumerator?.nextObject() as? URL {
          if entry.pathExtension == "swift", try entry.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            files.insert(entry.standardizedFileURL)
          }
        }
        if let traversalError { throw traversalError }
      } else if values.isRegularFile == true, url.pathExtension == "swift" {
        files.insert(url)
      } else {
        throw InputError("Expected a Swift file or directory at \(path)")
      }
    }
    guard !files.isEmpty else { throw InputError("The supplied paths contain no Swift files.") }
    return files.sorted { $0.path < $1.path }
  }

  private static func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("visor-lint: \(message)\n".utf8))
    exit(2)
  }
}

// MARK: - InputError

private struct InputError: LocalizedError {
  init(_ message: String) {
    errorDescription = message
  }

  let errorDescription: String?
}
