// Created by avdn-dev.

import Testing
@testable import VISORLintRules

struct UsageTests {
  @Test
  func `Only the matching bound action redispatches itself`() {
    let source = #"""
    import VISOR
    @ViewModel final class Editor {
      enum Action {
        @StateBinding(\State.title) case edit(String)
        case reset
      }
      func handle(_ action: Action) -> ActionCompletion {
        switch action {
        case let .edit(value):
          self.bindings.title.wrappedValue = value
          updateState(\.title, to: value)
        case .reset:
          bindings.title.wrappedValue = ""
        }
        return .completed
      }
    }
    """#
    let findings = lint(source)
    #expect(findings.map(\.rule) == ["recursive-state-binding"])
    #expect(findings.first?.severity == .error)
    #expect(findings.first?.line == 10)
  }

  @Test
  func `Recursive binding checks work across multi-case switches, compound writes, and extensions`() {
    let source = #"""
    import VISOR
    @ViewModel final class Counter {
      enum Action {
        @StateBinding(\State.count) case setCount(Int)
        case other
      }
    }
    extension Counter {
      func handle(_ action: Action) -> ActionCompletion {
        switch action {
        case .other:
          let bindings = OtherBindings()
          bindings.count.wrappedValue = 0
        case .setCount(let value), .other:
          bindings.count.wrappedValue += value
        }
        return .completed
      }
    }
    """#
    let findings = lint(source)
    #expect(findings.map(\.rule) == ["recursive-state-binding"])
    #expect(findings.first?.severity == .error)
    #expect(findings.first?.line == 15)
  }

  @Test
  func `Only a fresh source created in the getter changes identity`() {
    let source = """
      import VISORObservation
      struct Status {
        let baseline: ObservationSource<Int> = .constant(0)
        var stable: ObservationSource<Int> { baseline }
        var current: ObservationSource<Int> { channel.source }
        var repeated: ObservationSource<Int> { .constant(0) }
        var temporary: ObservationSource<Int> { get { return ObservationChannel(0).source } }
      }
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == ["unstable-observation-source", "unstable-observation-source"])
    #expect(findings.allSatisfy { $0.severity == .error })
  }

  @Test
  func `A temporary owner is released after submission`() {
    let source = """
      import VISOR
      func load() {
        LatestEffect().run { 42 }
        LatestEffect.init().run { 42 }
        VISOR.ConcurrentEffects().run { 42 }
        SerialEffectQueue().enqueue { 42 }
        let owner = LatestEffect()
        owner.run { 42 }
      }
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == Array(repeating: "unretained-effect-owner", count: 4))
    #expect(findings.allSatisfy { $0.severity == .error })
  }

  @Test
  func `An operation that awaits its own retained owner cannot finish`() {
    let source = """
      import VISOR
      class Editor {
        let queue = SerialEffectQueue()
        let other = SerialEffectQueue()
        func save() {
          queue.enqueue {
            await self.queue.finish()
            await self.other.finish()
            Task { await self.queue.finish() }
            while let queue = anotherOwner() { await queue.finish() }
          }
          let queue = OtherQueue()
          queue.enqueue { await queue.finish() }
        }
      }
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == ["effect-waits-for-itself"])
    #expect(findings.first?.severity == .error)
  }

  @Test
  func `An effect may capture inputs without retaining its delivery target`() {
    let source = """
      import VISOR
      class Editor {
        let worker = LatestEffect()
        func save() {
          worker.run(for: self) { [value = self.value] in value } receive: { model, value in model.apply(value) }
          worker.run(for: self) { [self] in value } receive: { _, value in self.apply(value) }
          worker.run(for: self) { [weak self] in self?.value } receive: { _, _ in }
          worker.run(for: self) { [owner = self] in owner.value } receive: { _, _ in }
          worker.run(for: self) { decode(Status.self) } receive: { _, _ in }
        }
      }
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == Array(repeating: "strong-effect-owner", count: 3))
    #expect(findings.allSatisfy { $0.severity == .error })
  }

  @Test
  func `Strong effect owner catches nested closures and bound instance methods`() {
    let source = """
      import VISOR
      final class Editor {
        let worker = LatestEffect()
        let storedOperation: () async -> Int = { 1 }
        func load() async -> Int { 42 }
        func apply(_ value: Int) {}
        func save() {
          worker.run(for: self) { [service] in await service.load() } receive: { _, value in
            withAnimation { self.apply(value) }
          }
          worker.run(for: self, operation: self.load) { model, value in model.apply(value) }
          worker.run(for: self, operation: load) { model, value in model.apply(value) }
          worker.run(for: self, operation: self.storedOperation) { model, value in model.apply(value) }
        }
      }
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == Array(repeating: "strong-effect-owner", count: 3))
    #expect(findings.allSatisfy { $0.severity == .error })
    #expect(findings.map(\.line) == [9, 11, 12])
  }

  @Test
  func `A routed factory needs a router`() {
    let source = """
      import VISOR
      @ViewModel final class Editor {}
      func make() {
        let routed: Editor.Factory = .routed { router in Editor(router: router) }
        routed.makeViewModel()
        ViewModelFactory<Editor>.routed { Editor(router: $0) }.makeViewModel()
        let plain = Editor.Factory { Editor() }
        plain.makeViewModel()
        Other.Factory.routed { Editor() }.makeViewModel()
        var replaced: Editor.Factory = .routed { Editor(router: $0) }
        replaced = Editor.Factory { Editor() }
        replaced.makeViewModel()
      }
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == ["routed-factory-without-router", "routed-factory-without-router"])
    #expect(findings.allSatisfy { $0.severity == .error })
  }

  @Test
  func `A modal ID remains stable for the presentation`() {
    let source = """
      import Foundation
      import VISOR
      struct Modal: VISOR.SheetDestination { var id: UUID { UUID() } }
      struct Screen: FullScreenDestination {
        let id = UUID()
        func anotherID() -> UUID { var id: UUID { UUID() }; return id }
      }
      struct Unrelated: Identifiable { var id: UUID { UUID() } }
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == ["unstable-modal-identity"])
    #expect(findings.first?.severity == .error)
  }

  @Test
  func `Modal identity checks work with SwiftUI re-exports, uuidString, PresentableDestination, and extensions`() {
    let source = """
      import SwiftUI
      import VISOR
      enum SheetModal: SheetDestination {
        case settings
        var id: UUID { UUID() }
      }
      struct PresentableModal: PresentableDestination {
        var id: String { UUID().uuidString }
      }
      struct ExtendedModal {
        var id: UUID { UUID.init() }
      }
      extension ExtendedModal: FullScreenDestination {}
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == Array(repeating: "unstable-modal-identity", count: 3))
    #expect(findings.allSatisfy { $0.severity == .error })
    #expect(findings.map(\.line) == [5, 8, 11])
  }

  @Test
  func `Local types and unrelated modules can use the same names`() {
    let source = """
      import VISOR
      class LatestEffect {}
      func generic<ConcurrentEffects>(_ owner: ConcurrentEffects.Type) { ConcurrentEffects().run {} }
      func shadowed(_ SerialEffectQueue: () -> Other) { SerialEffectQueue().enqueue {} }
      func local() { LatestEffect().run {} }
      """
    #expect(lint(source).isEmpty)
    #expect(lint("import OtherKit\nfunc local() { LatestEffect().run {} }").isEmpty)
  }
}
