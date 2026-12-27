// Created by avdn-dev.

import Foundation
import PackagePlugin

@main
struct VISORLintPlugin: CommandPlugin {
  func performCommand(context: PluginContext, arguments: [String]) async throws {
    let tool = try context.tool(named: "visor-lint")
    let packageDirectory = context.package.directoryURL
    var batches = [[String]]()
    if arguments.allSatisfy({ $0 == "--idioms" }) {
      for target in context.package.targets {
        guard let sourceTarget = target as? SwiftSourceModuleTarget else { continue }
        let paths = sourceTarget.sourceFiles(withSuffix: ".swift").map(\.url.path).sorted()
        // Stay below the host's argument-size limit for large targets.
        for start in stride(from: 0, to: paths.count, by: 100) {
          batches.append(arguments + paths[start..<min(start + 100, paths.count)])
        }
      }
    } else {
      batches.append(arguments)
    }
    var failed = false
    for batch in batches {
      let process = Process()
      process.executableURL = tool.url
      process.currentDirectoryURL = packageDirectory
      process.arguments = batch
      try process.run()
      process.waitUntilExit()
      if process.terminationStatus != 0 || process.terminationReason != .exit {
        failed = true
      }
    }
    if failed { Diagnostics.error("VISOR source checks failed") }
  }
}
