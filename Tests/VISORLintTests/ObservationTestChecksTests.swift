// Created by avdn-dev.

import Foundation
import Testing
@testable import VISORLintRules

struct ObservationTestChecksTests {
  @Test
  func `Observation windows require a completed perform on the same handle`() {
    let findings = lint(#"""
    import VISORTesting
    try await observe(sut) { test in
      test.expect(\.phase, hasExactChanges: [])
      await test.perform {
        test.expect(\.phase, hasExactChanges: [])
        await test.perform(.retry)
        other.expect(\.phase, hasExactChanges: [])
        await other.perform(.retry)
      }
      test.expect(\.phase, hasExactChanges: [])
      test.expect(\.phase, alwaysSatisfies: { _ in true })
    }
    """#)
    #expect(findings.map(\.rule) == ["expect-before-perform-completes", "expect-before-perform-completes", "nested-perform"])
    #expect(findings.first?.message.contains("Complete a perform") == true)
    #expect(findings.dropFirst().first?.message.contains("outside the active perform") == true)
    #expect(findings.map(\.line) == [3, 5, 6])
    #expect(findings.allSatisfy { $0.severity == .error })
  }

  @Test
  func `Shadowed handles and indirect operations do not prove a missing window`() {
    let findings = lint(#"""
    import VISORTesting
    try await observe(sut) { test in
      try await exercise(test)
      test.expect(\.flag, hasExactChanges: [])
      await test.perform {
        let test = Other()
        await test.perform(.retry)
      }
    }
    try await observe(sut) { test in
      let value = try await test.perform { try await load() }
      test.expect(\.value, hasExactChanges: [value])
    }
    try await observe(sut) { test in
      if shouldRun { await test.perform(.retry) }
      test.expect(\.flag, hasExactChanges: [])
    }
    """#)
    #expect(findings.isEmpty)
  }

  @Test
  func `Only a repeated immutable model opens a nested observation of the same model`() {
    let findings = lint("""
      import VISORTesting
      func exercise() async throws {
        let sut = Model()
        try await observe(sut) { test in
          try await VISORTesting.observe(sut) { _ in }
          try await observe(other) { _ in }
          try await Other.observe(sut) { _ in }
        }
        try await observe(sut) { test in
          let sut = Model()
          try await observe(sut) { _ in }
        }
        var moving = Model()
        try await observe(moving) { test in
          moving = Model()
          try await observe(moving) { _ in }
        }
      }
      """)
    #expect(findings.map(\.rule) == ["nested-observation-of-same-model"])
    #expect(findings.first?.line == 5)
  }

  @Test
  func `History capacity must be a positive integer`() {
    let findings = lint("""
      import func VISORTesting.observe
      try await observe(sut, maximumCommitCountPerAction: 0) { _ in }
      try await VISORTesting.observe(sut, maximumCommitCountPerAction: -1) { _ in }
      try await observe(sut, maximumCommitCountPerAction: 1) { _ in }
      try await observe(sut, maximumCommitCountPerAction: limit) { _ in }
      try await Other.observe(sut, maximumCommitCountPerAction: 0) { _ in }
      """)
    #expect(findings.map(\.rule) == ["invalid-history-capacity", "invalid-history-capacity"])
  }

  @Test
  func `Adjacent literal changes cannot be repeated in an exact history`() {
    let findings = lint(#"""
    import VISORTesting
    try await observe(sut) { test in
      await test.perform(.save)
      test.expect(\.count, hasExactChanges: [1, 2, 2])
      test.expect(\.title, hasExactChanges: ["A", "A"])
      test.expect(\.flag, hasExactChanges: [true, true])
      test.expect(\.id, hasExactChanges: [nil, nil])
      test.expect(\.count, hasExactChanges: [1, 2, 1])
      test.expect(\.count, hasExactChanges: [1, next(), 1])
      test.expect(\.title, hasExactChanges: ["\(next())", "\(next())"])
      test.expect(\.id, hasExactChanges: [.next, .next])
    }
    """#)
    #expect(findings.map(\.rule) == Array(repeating: "duplicate-exact-change", count: 4))
    #expect(findings.map(\.line) == [4, 5, 6, 7])
  }

  @Test
  func `A direct action can replace an entire operation that only joins the same action`() {
    let source = """
      import VISORTesting
      try await observe(sut) { test in
        await test.perform { await sut.handle(.refresh).wait() }
        await test.perform { await other.handle(.refresh).wait() }
        await test.perform { await sut.handle(.update(next())).wait() }
        await test.perform { await sut.handle(.refresh).wait(); record() }
        await test.perform(.refresh)
      }
      """
    #expect(lint(source).isEmpty)
    let findings = lint(source, includeIdioms: true)
    #expect(findings.map(\.rule) == ["prefer-direct-perform"])
    #expect(findings.first?.severity == .warning)
  }

  @Test
  func `Only a fixed yield loop in an observation test suggests an event wait`() {
    let findings = lint("""
      import VISORTesting
      for _ in 0..<10 { await Task.yield() }
      try await observe(sut) { test in
        for _ in 0..<10 { await Task.yield() }
        await test.perform {
          for _ in 1...3 { await Task.yield() }
          for _ in 1...3 { await update(); await Task.yield() }
        }
      }
      """)
    #expect(findings.map(\.rule) == ["polling-in-observation-test", "polling-in-observation-test"])
    #expect(findings.allSatisfy { $0.severity == .warning })
  }

  @Test
  func `A typed observation source wait respects test and suite time limits`() {
    let findings = lint("""
      import Testing
      import VISORTesting
      import VISORObservation
      struct Tests {
        let snapshots: ObservationSource<Bool> = .constant(false)
        @Test func unbounded() async throws {
          try await snapshots.waitUntil { $0 }
          try await other.waitUntil { $0 }
        }
        @Test(.timeLimit(.minutes(1))) func bounded() async throws {
          try await snapshots.waitUntil { $0 }
        }
      }
      @Suite(.timeLimit(.minutes(1))) struct BoundedTests {
        @Test func sample() async throws {
          let snapshots: ObservationSource<Bool> = .constant(false)
          try await snapshots.waitUntil { $0 }
        }
      }
      """)
    #expect(findings.map(\.rule) == ["unbounded-snapshot-wait"])
    #expect(findings.first?.severity == .warning)
  }

  @Test
  func `Shadowed observation helpers and foreign test scopes are ignored`() {
    let source = #"""
    import VISORTesting
    func observe(_ value: Int, body: (Other) -> Void) {}
    observe(1) { test in
      test.expect(\.flag, hasExactChanges: [true, true])
    }
    Other.observe(sut) { test in
      test.expect(\.flag, hasExactChanges: [])
    }
    """#
    #expect(lint(source).isEmpty)
    #expect(lint(source.replacingOccurrences(of: "import VISORTesting", with: "import VISOR")).isEmpty)
  }
}
