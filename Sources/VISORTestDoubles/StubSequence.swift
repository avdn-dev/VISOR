// MARK: - StubSequenceDiagnostics

package nonisolated enum StubSequenceDiagnostics {
  package static func exhaustedMessage<Value>(for valueType: Value.Type) -> String {
    "StubSequence<\(String(reflecting: valueType))> exhausted. Add another value before calling next()."
  }
}

// MARK: - StubSequence

/// A value-semantic queue of deterministic return values for a generated stub.
///
/// Values are stored in reverse order once and removed with `popLast()`, so
/// each call to ``next(file:line:)`` is amortised O(1).
public nonisolated struct StubSequence<Value> {

  // MARK: Lifecycle

  /// Creates a sequence from values returned in array order.
  public init(_ values: [Value]) {
    remainingValues = Array(values.reversed())
  }

  /// Creates a non-empty sequence from variadic values.
  public init(_ first: Value, _ rest: Value...) {
    remainingValues = Array(rest.reversed())
    remainingValues.append(first)
  }

  // MARK: Public

  /// Whether every configured value has been consumed.
  public var isEmpty: Bool {
    remainingValues.isEmpty
  }

  /// The number of values that have not yet been consumed.
  public var remainingCount: Int {
    remainingValues.count
  }

  /// Removes and returns the next configured value.
  ///
  /// Exhaustion is a test-configuration error and fails immediately with a
  /// diagnostic naming `Value` and the call site.
  public mutating func next(
    file: StaticString = #file,
    line: UInt = #line,
  ) -> Value {
    guard let value = remainingValues.popLast() else {
      fatalError(
        StubSequenceDiagnostics.exhaustedMessage(for: Value.self),
        file: file,
        line: line,
      )
    }
    return value
  }

  // MARK: Private

  private var remainingValues: [Value]

}

// MARK: Sendable

nonisolated extension StubSequence: Sendable where Value: Sendable { }

// MARK: Equatable

nonisolated extension StubSequence: Equatable where Value: Equatable { }
