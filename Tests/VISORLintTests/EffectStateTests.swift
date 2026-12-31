// Created by avdn-dev.

import Testing
@testable import VISORLintRules

struct EffectStateTests {
  @Test
  func `Only a direct state write immediately after suspension needs a currentness reminder`() {
    let findings = lint(#"""
    import VISOR
    @ViewModel final class Model {
      let search = LatestEffect()
      func load() {
        search.runWithContext { [weak self, service] context in
          let cached = await service.cached()
          self?.updateState(\.items, to: cached)
          let fresh = try await service.refresh()
          try context.checkCancellation()
          self?.updateState(\.items, to: fresh)
        }
        other.runWithContext { context in
          await fetch()
          self.updateState(\.items, to: [])
        }
      }
    }
    """#)
    #expect(findings.map(\.rule) == ["stale-effect-commit"])
    #expect(findings.first?.severity == .warning)
    #expect(findings.first?.line == 7)
  }

  @Test
  func `Stale effect commits are caught inside do and if blocks and with implicit self`() {
    let findings = lint(#"""
    import VISOR
    @ViewModel final class Model {
      let search = LatestEffect()
      func load() {
        search.runWithContext { [weak self, service] context in
          do {
            var result = [String]()
            result = try await service.refresh()
            updateState(\.items, to: result)
          } catch {}
        }
      }
    }
    """#)
    #expect(findings.map(\.rule) == ["stale-effect-commit"])
    #expect(findings.first?.severity == .warning)
    #expect(findings.first?.line == 9)
  }

  @Test
  func `A queued state argument may change between submission and execution`() {
    let findings = lint("""
      import VISOR
      @ViewModel final class Model {
        let writes = SerialEffectQueue()
        func save() {
          writes.enqueue { await service.save(self.state.name) }
          writes.enqueue { [name = self.state.name] in await service.save(name) }
          writes.enqueue { await service.save(other.state.name) }
          writes.enqueue { let later = { service.save(self.state.name) } }
          writes.enqueue(for: self) { await service.prepare() } receive: { model, _ in
            model.apply(model.state.name)
          }
        }
      }
      """)
    #expect(findings.map(\.rule) == ["queued-state-reread"])
    #expect(findings.first?.severity == .warning)
    #expect(findings.first?.line == 5)
  }

  @Test
  func `Queued state rereads are caught in local bindings, nested properties, and conditions`() {
    let findings = lint("""
      import VISOR
      @ViewModel final class Model {
        let writes = SerialEffectQueue()
        func save() {
          writes.enqueue {
            let name = self.state.name
            await service.save(name)
          }
          writes.enqueue {
            if self.state.isEnabled { await service.save(self.state.user.name) }
          }
        }
      }
      """)
    #expect(findings.map(\.rule) == ["queued-state-reread", "queued-state-reread"])
    #expect(findings.allSatisfy { $0.severity == .warning })
    #expect(findings.map(\.line) == [6, 10])
  }
}
