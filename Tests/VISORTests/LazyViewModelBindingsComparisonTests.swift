#if canImport(AppKit)
import AppKit
import Observation
import SwiftUI
import Testing
import VISORTesting
@testable import VISOR

// MARK: - ComparisonBindingsModel

@MainActor
@Observable
@ViewModel
private final class ComparisonBindingsModel {
  final class State {
    private(set) var isEnabled = false
  }

  enum Action {
    @StateBinding(\State.isEnabled)
    case enabledChanged(Bool)
  }

  @discardableResult
  func handle(_ action: Action) -> ActionCompletion {
    switch action {
    case .enabledChanged(let value): updateState(\.isEnabled, to: value)
    }
    return .completed
  }
}

// MARK: - ComparisonDriver

/// Rebuilds the rows below without changing what the bindings rows are given.
@MainActor
@Observable
private final class ComparisonDriver {
  var tick = 0
}

// MARK: - ComparisonCounts

@MainActor
private final class ComparisonCounts {
  let tickRowEvaluated = TestEventCounter()
  let readingRowEvaluated = TestEventCounter()
  var namespaceRowEvaluations = 0
  var bindingRowEvaluations = 0
  var bindings: ViewModelBindings<ComparisonBindingsModel>?
}

// MARK: - ComparisonScreen

@LazyViewModel(ComparisonBindingsModel.self)
private struct ComparisonScreen: View {
  let driver: ComparisonDriver
  let counts: ComparisonCounts

  func readyContent(
    state _: ComparisonBindingsModel.State,
    bindings: ViewModelBindings<ComparisonBindingsModel>,
  ) -> some View {
    counts.bindings = bindings
    return VStack {
      ComparisonTickRow(tick: driver.tick, counts: counts)
      ComparisonNamespaceRow(counts: counts, bindings: bindings)
      ComparisonBindingRow(counts: counts, isEnabled: bindings.isEnabled)
      ComparisonReadingRow(counts: counts, isEnabled: bindings.isEnabled)
    }
  }
}

// MARK: - ComparisonTickRow

/// Control: its input changes with each tick, so SwiftUI must evaluate it again.
private struct ComparisonTickRow: View {
  let tick: Int
  let counts: ComparisonCounts

  var body: some View {
    let _ = counts.tickRowEvaluated.record()
    Text("Tick \(tick)")
  }
}

// MARK: - ComparisonNamespaceRow

private struct ComparisonNamespaceRow: View {
  let counts: ComparisonCounts
  let bindings: ViewModelBindings<ComparisonBindingsModel>

  var body: some View {
    let _ = counts.namespaceRowEvaluations += 1
    Text("Bindings")
  }
}

// MARK: - ComparisonBindingRow

private struct ComparisonBindingRow: View {
  let counts: ComparisonCounts
  @Binding var isEnabled: Bool

  var body: some View {
    let _ = counts.bindingRowEvaluations += 1
    Text("One binding")
  }
}

// MARK: - ComparisonReadingRow

/// Reads its binding, so a write must evaluate it again.
private struct ComparisonReadingRow: View {
  let counts: ComparisonCounts
  @Binding var isEnabled: Bool

  var body: some View {
    let _ = counts.readingRowEvaluated.record()
    Text(isEnabled ? "Enabled" : "Disabled")
  }
}

// MARK: - LazyViewModelBindingsComparisonTests

@Suite("Lazy view bindings comparison")
@MainActor
struct LazyViewModelBindingsComparisonTests {
  @Test(.timeLimit(.minutes(1)))
  func `Rows that store ready bindings are skipped when their parent rebuilds them, and a row that reads one follows writes`(
  ) async throws {
    // Given
    let model = ComparisonBindingsModel()
    let driver = ComparisonDriver()
    let counts = ComparisonCounts()
    let hostingView = NSHostingView(rootView: ComparisonScreen(driver: driver, counts: counts)
      .environment(ComparisonBindingsModel.Factory { model }))
    hostingView.frame = NSRect(x: 0, y: 0, width: 320, height: 200)
    hostingView.layoutSubtreeIfNeeded()
    try await counts.tickRowEvaluated.wait()
    var rebuilds = 0
    func rebuild() async throws {
      rebuilds += 1
      driver.tick += 1
      hostingView.layoutSubtreeIfNeeded()
      try await counts.tickRowEvaluated.wait(untilEventCount: rebuilds + 1)
    }

    // When - SwiftUI prepares its comparison of a binding in the background, so
    // the first rebuilds may still evaluate the rows; rebuild until one does not.
    var hasSettled = false
    while !hasSettled, rebuilds < 50 {
      let evaluations = counts.namespaceRowEvaluations + counts.bindingRowEvaluations
      try await rebuild()
      hasSettled = counts.namespaceRowEvaluations + counts.bindingRowEvaluations == evaluations
      if !hasSettled { try await Task.sleep(for: .milliseconds(20)) }
    }
    let settledNamespaceRowEvaluations = counts.namespaceRowEvaluations
    let settledBindingRowEvaluations = counts.bindingRowEvaluations

    // Then
    #expect(hasSettled)

    // When
    for _ in 1...3 {
      try await rebuild()
    }

    // Then
    #expect(counts.tickRowEvaluated.count == rebuilds + 1)
    #expect(counts.namespaceRowEvaluations == settledNamespaceRowEvaluations)
    #expect(counts.bindingRowEvaluations == settledBindingRowEvaluations)

    // When
    let readingRowEvaluations = counts.readingRowEvaluated.count
    try #require(counts.bindings).isEnabled.wrappedValue = true
    hostingView.layoutSubtreeIfNeeded()
    try await counts.readingRowEvaluated.wait(untilEventCount: readingRowEvaluations + 1)

    // Then
    #expect(model.state.isEnabled)
    #expect(counts.namespaceRowEvaluations == settledNamespaceRowEvaluations)
  }
}
#endif
