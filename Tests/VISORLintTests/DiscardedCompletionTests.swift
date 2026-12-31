// Created by avdn-dev.

import Testing
@testable import VISORLintRules

struct DiscardedCompletionTests {
  @Test
  func `A direct action discard warns only when requested`() {
    let source = """
      import VISORTesting
      func exercise(_ player: Player) async throws {
        try await observe(player) { test in
          await test.perform { _ = player.handle(.save) }
          await test.perform { player.handle(.save) }
          let completion = try await test.perform { player.handle(.save) }
          await test.perform(.save)
          await test.perform { await player.handle(.save).wait() }
          await test.perform { _ = other.handle(.save) }
          await test.perform { _ = player.handle(.done) }
        }
        try await observe(context.sut) { test in
          await test.perform { context.sut.handle(.save) }
        }
      }
      """
    #expect(lint(source).isEmpty)
    let findings = lint(source, includeIdioms: true)
    #expect(findings.map(\.rule) == [
      "discarded-action-completion",
      "discarded-action-completion",
      "prefer-direct-perform",
      "discarded-action-completion",
      "discarded-action-completion",
    ])
    #expect(findings.allSatisfy { $0.severity == .warning })
    #expect(findings.map(\.line) == [4, 5, 8, 10, 13])
  }

  @Test
  func `Shadowed models and test handles do not match`() {
    let source = """
      import VISORTesting
      func exercise(_ player: Player) async throws {
        try await VISORTesting.observe(player) { test in
          let player = makeOtherPlayer()
          await test.perform { _ = player.handle(.save) }
        }
        try await VISORTesting.observe(player) { test in
          let test = OtherTest()
          await test.perform { _ = player.handle(.save) }
        }
      }
      """
    #expect(lint(source, includeIdioms: true).isEmpty)
  }

  @Test
  func `Unrelated observation helpers do not match`() {
    let source = """
      import VISORTesting
      func exercise() async throws {
        let observe = Factory.observe
        try await observe(sut) { test in
          await test.perform { _ = sut.handle(.save) }
        }
        try await Other.observe(sut) { test in
          await test.perform { _ = sut.handle(.save) }
        }
      }
      """
    #expect(lint(source, includeIdioms: true).isEmpty)
  }
}
