// Created by avdn-dev.

import Foundation
import PackagePlugin

@main
struct VISORLintPlugin: CommandPlugin {
  func performCommand(context: PluginContext, arguments: [String]) async throws {
    let tool = try context.tool(named: "VISORLint")
    let packageDirectory = context.package.directoryURL
    var batches = [[String]]()
    let options = arguments.filter { $0 == "--warn-discarded-completion" }
    if arguments.count == options.count {
      for target in context.package.targets {
        guard let sourceTarget = target as? SwiftSourceModuleTarget else { continue }
        let paths = sourceTarget.sourceFiles(withSuffix: ".swift").map(\.url.path).sorted()
        // Stay below the host's argument-size limit for large targets.
        for start in stride(from: 0, to: paths.count, by: 100) {
          batches.append(options + paths[start..<min(start + 100, paths.count)])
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
