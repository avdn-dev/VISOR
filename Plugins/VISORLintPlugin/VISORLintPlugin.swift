// Created by avdn-dev.

import Foundation
import PackagePlugin

@main
struct VISORLintPlugin: CommandPlugin {

  // MARK: Internal

  func performCommand(context: PluginContext, arguments: [String]) async throws {
    let tool = try context.tool(named: "visor-lint")
    let packageDirectory = context.package.directoryURL

    let inspection = inspectArguments(arguments)
    let process = Process()
    process.executableURL = tool.url
    process.currentDirectoryURL = packageDirectory

    if inspection.isInfoOnly || inspection.hasExplicitPaths {
      process.arguments = arguments
      try process.run()
      process.waitUntilExit()
    } else {
      let paths = context.package.targets
        .compactMap { $0 as? SwiftSourceModuleTarget }
        .flatMap { $0.sourceFiles(withSuffix: ".swift").map(\.url.path) }
        .sorted()
      guard !paths.isEmpty else { return }
      let pipe = Pipe()
      process.arguments = arguments + ["--paths-file", "-"]
      process.standardInput = pipe
      try process.run()
      let payload = paths.joined(separator: "\n") + "\n"
      pipe.fileHandleForWriting.write(Data(payload.utf8))
      try pipe.fileHandleForWriting.close()
      process.waitUntilExit()
    }

    if process.terminationReason != .exit || process.terminationStatus != 0 {
      if process.terminationStatus == 2 {
        Diagnostics.error("Invalid visor-lint invocation")
      } else {
        Diagnostics.error("VISOR source checks failed")
      }
    }
  }

  // MARK: Private

  private func inspectArguments(_ arguments: [String]) -> (isInfoOnly: Bool, hasExplicitPaths: Bool) {
    let valueFlags: Set<String> = ["--format", "--exclude", "--only", "--disable", "--paths-file"]
    let infoFlags: Set<String> = ["-h", "--help", "--version", "--list-rules"]
    var isInfoOnly = false
    var hasExplicitPaths = false
    var endOfOptions = false
    var index = 0

    while index < arguments.count {
      let arg = arguments[index]
      if endOfOptions || !arg.hasPrefix("-") {
        hasExplicitPaths = true
        index += 1
        continue
      }
      if arg == "--" {
        endOfOptions = true
        index += 1
        continue
      }
      let flag = arg.firstIndex(of: "=").map { String(arg[..<$0]) } ?? arg
      if infoFlags.contains(flag) {
        isInfoOnly = true
      } else if flag == "--paths-file" {
        hasExplicitPaths = true
        if !arg.contains("=") { index += 1 }
      } else if valueFlags.contains(flag), !arg.contains("=") {
        index += 1
      }
      index += 1
    }

    return (isInfoOnly, hasExplicitPaths)
  }
}
