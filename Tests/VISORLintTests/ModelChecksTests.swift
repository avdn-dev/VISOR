// Created by avdn-dev.

import Testing
@testable import VISORLintRules

struct ModelChecksTests {
  @Test
  func `A model can synthesise simple assignment and default state construction`() {
    let source = """
      import VISOR
      @ViewModel final class Model {
        let service: Service
        let state: State
        final class State { var name = "" }
        init(service: Service) {
          self.service = service
          self.state = State()
        }
      }
      """
    #expect(lint(source).isEmpty)
    let findings = lint(source, includeIdioms: true)
    #expect(findings.map(\.rule) == ["prefer-synthesised-initialisation"])
    #expect(findings.first?.severity == .warning)
    #expect(findings.first?.line == 6)
  }

  @Test
  func `Initialisation policy and the public signature are respected`() {
    let source = """
      import VISOR
      @ViewModel final class Custom {
        let state: State
        final class State { var name = ""; init() {} }
        init() { self.state = State() }
      }
      @ViewModel final class DefaultArgument {
        let service: Service
        let state: State
        final class State { var flag = false }
        init(service: Service = .live) {
          self.service = service
          self.state = State()
        }
      }
      @ViewModel public final class InternalInitialiser {
        public let state: State
        public final class State { var count = 0 }
        init() { state = State() }
      }
      @ViewModel final class Derived {
        let state: State
        final class State { var count = 0 }
        init() { state = State(); configure() }
      }
      """
    #expect(lint(source, includeIdioms: true).isEmpty)
  }

  @Test
  func `Only a model iterating an explicit observation source receives guidance`() {
    let findings = lint("""
      import VISOR
      import VISORObservation
      final class Service {
        @ObservationState var status = 0
        let snapshots: ObservationSource<Status>
        func listen() async throws {
          for try await value in snapshots { apply(value) }
        }
      }
      @ViewModel final class Model {
        let snapshots: ObservationSource<Status>
        let channel = ObservationChannel(0)
        let service: Service
        let events: AsyncStream<Int>
        func listen() async throws {
          for try await value in snapshots { apply(value) }
          for try await value in channel.source { apply(value) }
          for try await value in service.statusSnapshots { apply(value) }
          for await event in events { log(event) }
        }
      }
      """)
    #expect(findings.map(\.rule) == Array(repeating: "prefer-declarative-observation", count: 3))
    #expect(findings.allSatisfy { $0.severity == .warning })
  }

  @Test
  func `Only consecutive cancellation and replacement of the same task suggest a latest effect`() {
    let source = """
      import VISOR
      @ViewModel final class Model {
        private var work: Task<Void, Never>?
        private var other: Task<Void, Never>?
        func start() {
          work?.cancel()
          work = Task { await reload() }
          other?.cancel()
          work = Task { await reload() }
          work?.cancel()
          work = nil
        }
      }
      """
    #expect(lint(source).isEmpty)
    let findings = lint(source, includeIdioms: true)
    #expect(findings.map(\.rule) == ["prefer-effect-owner"])
    #expect(findings.first?.severity == .warning)
    #expect(findings.first?.line == 7)
  }
}
