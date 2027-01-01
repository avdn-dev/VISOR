// Created by avdn-dev.

import Testing
@testable import VISORLintRules

struct EffectAndBindingTests {
  @Test
  func `A conditional case matches the right action and excludes the else branch`() {
    let source = #"""
    import VISOR
    @ViewModel final class Editor {
      enum Action {
        @StateBinding(\State.title) case edit(String)
        case other
      }
      func handle(_ event: Self.Action) -> ActionCompletion {
        if case let .edit(value) = event {
          self.bindings.title.wrappedValue = value
        } else {
          bindings.title.wrappedValue = ""
        }
        if canEdit, case .edit(let value) = event {
          bindings.title.wrappedValue = value
          schedule { bindings.title.wrappedValue = value }
        }
        if case .edit(let value) = another { bindings.title.wrappedValue = value }
        return .completed
      }
    }
    """#
    let findings = lint(source)
    #expect(findings.map(\.rule) == ["recursive-state-binding", "recursive-state-binding"])
    #expect(findings.map(\.line) == [9, 14])
  }

  @Test
  func `A shorthand queue capture preserves the owner and an initialiser parameter can hide it`() {
    let source = """
      import VISOR
      class Editor {
        let queue = SerialEffectQueue()
        init(queue: SerialEffectQueue) {
          self.queue.enqueue { [queue] in await queue.finish() }
        }
        func save() {
          queue.enqueue { [queue] in await queue.finish() }
          queue.enqueue { [queue = other] in await queue.finish() }
          queue.enqueue { [alias = queue] in await alias.finish() }
          queue.enqueue { [alias = self.queue] in await alias.finish() }
          queue.enqueue { [alias = other] in await alias.finish() }
          queue.enqueue { [queue] in
            let queue = Other()
            await queue.finish()
          }
        }
      }
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == Array(repeating: "effect-waits-for-itself", count: 3))
    #expect(findings.map(\.line) == [8, 10, 11])
  }

  @Test
  func `A trailing receiver after an explicit operation can retain its owner`() {
    let source = """
      import VISOR
      class Editor {
        let loader = LatestEffect()
        func save() {
          loader.run(for: self, operation: { 42 }) { _, value in self.accept(value) }
          loader.run(for: self, operation: load) { [self] _, value in accept(value) }
          loader.run(for: self, operation: load) { [weak self] _, value in self?.accept(value) }
          loader.run(for: self, operation: { 42 }) { model, value in model.accept(value) }
        }
      }
      """
    #expect(lint(source).map(\.rule) == ["strong-effect-owner", "strong-effect-owner"])
  }

  @Test
  func `Serial capacity must be a positive count`() {
    let source = """
      import VISOR
      let first = SerialEffectQueue(capacity: 0)
      let second = VISOR.SerialEffectQueue(capacity: -12)
      let third: SerialEffectQueue = .init(capacity: 0x00)
      let fourth = SerialEffectQueue(capacity: +0)
      let fifth = SerialEffectQueue(capacity: (-1))
      let valid = SerialEffectQueue(capacity: 1)
      let inferred = SerialEffectQueue(capacity: limit)
      let other = AnotherQueue(capacity: 0)
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == Array(repeating: "invalid-effect-capacity", count: 5))
    #expect(findings.allSatisfy { $0.severity == .error })
    #expect(lint("import VISOR\nstruct SerialEffectQueue { let capacity: Int }\nlet x = SerialEffectQueue(capacity: 0)").isEmpty)
  }

  @Test
  func `An unbounded serial queue cannot join a new submission from inside its own operation`() {
    let source = """
      import VISOR
      let queue = SerialEffectQueue()
      let other = SerialEffectQueue()
      let bounded = SerialEffectQueue(capacity: 1)
      let outside = queue.enqueue { 0 }
      queue.enqueue { [queue] in
        _ = await queue.enqueue { 1 }.result
        let second = queue.enqueue { 2 }
        _ = try await second.value()
        await queue.enqueue { 3 }.completion.wait()
        _ = await second.result
        _ = await other.enqueue { 4 }.result
        _ = await outside.result
        Task { _ = await queue.enqueue { 5 }.result }
      }
      bounded.enqueue { _ = await bounded.enqueue { 42 }.result }
      let custom: SerialEffectQueue = makeQueue()
      custom.enqueue { _ = await custom.enqueue { 42 }.result }
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == Array(repeating: "serial-effect-self-dependency", count: 3))
    #expect(findings.allSatisfy { $0.severity == .error })
    #expect(findings.map(\.line) == [7, 8, 10])
  }

  @Test
  func `A completion cannot retain a newly created local owner`() {
    let source = """
      import VISOR
      class Editor {
        let retained = LatestEffect()
        func save() -> ActionCompletion {
          let owner = LatestEffect()
          return owner.run { 42 }.completion
        }
        func reload() -> ActionCompletion {
          let owner = LatestEffect()
          store(owner)
          return owner.run { 42 }.completion
        }
        func load() -> ActionCompletion {
          return retained.run { 42 }.completion
        }
      }
      """
    let findings = lint(source)
    #expect(findings.map(\.rule) == ["unretained-effect-owner"])
    #expect(findings.first?.severity == .error)
  }

  @Test
  func `An action can return its effect completion and avoid redundant joins`() {
    let source = """
      import VISOR
      @ViewModel final class Editor {
        let owner = LatestEffect()
        @discardableResult
        func handle(_ action: Action) -> ActionCompletion {
          owner.run { 42 }
          return .completed
        }
        func other() -> ActionCompletion {
          owner.run { 42 }
          return .completed
        }
        func handle(_ other: Unrelated) -> ActionCompletion {
          owner.run { 42 }
          return .completed
        }
        func save() -> ActionCompletion { return owner.run { 42 }.completion }
      }
      let none = VISOR.ActionCompletion.all([])
      let single = ActionCompletion.all([work.completion])
      let multiple = ActionCompletion.all([first, second])
      let unrelated = Other.all([])
      """
    let standard = lint(source)
    #expect(standard.map(\.rule) == ["unjoined-action-effect"])
    #expect(standard.first?.severity == .warning)
    let findings = lint(source, includeIdioms: true)
    #expect(findings.map(\.rule) == ["unjoined-action-effect", "redundant-action-completion", "redundant-action-completion"])
    #expect(findings.allSatisfy { $0.severity == .warning })
  }

  @Test
  func `Unjoined switch effects and implicit redundant completions are reported`() {
    let source = """
      import VISOR
      @ViewModel final class Editor {
        let owner = LatestEffect()
        @discardableResult
        func handle(_ action: Action) -> ActionCompletion {
          switch action {
          case .save:
            owner.run { 42 }
          case .refresh:
            _ = owner.run { 99 }
          case .reset:
            return .all([])
          case .single:
            return .all([owner.run { 7 }.completion])
          }
          return .completed
        }
      }
      """
    let standard = lint(source)
    #expect(standard.map(\.rule) == ["unjoined-action-effect", "unjoined-action-effect"])
    #expect(standard.allSatisfy { $0.severity == .warning })
    let idioms = lint(source, includeIdioms: true)
    #expect(idioms.map(\.rule) == [
      "redundant-action-completion",
      "redundant-action-completion",
      "unjoined-action-effect",
      "unjoined-action-effect",
    ])
    #expect(idioms.allSatisfy { $0.severity == .warning })
  }
}
