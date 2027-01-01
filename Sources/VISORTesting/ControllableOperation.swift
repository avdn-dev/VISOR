import Foundation
import os

// MARK: - ControllableOperation

/// A deterministic asynchronous operation whose result and lifecycle are
/// controlled by a test.
///
/// Prepare every invocation synchronously before running it. The returned
/// token fixes that invocation's identity and optional metadata independently
/// of task scheduling.
nonisolated public final class ControllableOperation<
  Success: Sendable,
  Failure: Error & Sendable,
>: Sendable {

  // MARK: Lifecycle

  public init() { }

  // MARK: Public

  /// A stable identity for one prepared operation invocation.
  public struct Invocation<Metadata: Sendable>: Sendable {

    // MARK: Public

    public let ordinal: Int
    public let metadata: Metadata

    // MARK: Private

    fileprivate let operationID: UUID
  }

  public var startedCount: Int {
    lock.withLock { $0.startedCount }
  }

  public var cancelledCount: Int {
    lock.withLock { $0.cancelledCount }
  }

  public var finishedCount: Int {
    lock.withLock { $0.finishedCount }
  }

  /// Reserves an invocation identity synchronously.
  public func prepare() -> Invocation<Void> {
    prepare(metadata: ())
  }

  /// Reserves an invocation identity synchronously and carries its
  /// domain-specific metadata with the returned token.
  public func prepare<Metadata: Sendable>(
    metadata: Metadata
  ) -> Invocation<Metadata> {
    let ordinal = lock.withLock { state in
      let ordinal = state.nextOrdinal
      state.nextOrdinal += 1
      state.invocations[ordinal] = InvocationRecord()
      return ordinal
    }
    return Invocation(
      ordinal: ordinal,
      metadata: metadata,
      operationID: operationID,
    )
  }

  /// Runs a prepared invocation until the test resolves it.
  ///
  /// Pass a result through `onCancellation` when cancellation should resolve
  /// the invocation cooperatively. The default records cancellation without
  /// releasing the invocation.
  public func run(
    _ invocation: Invocation<some Sendable>,
    onCancellation cancellationResult: Result<Success, Failure>? = nil,
  ) async throws(Failure) -> Success {
    let ordinal = validatedOrdinal(of: invocation)

    let result = await withTaskCancellationHandler {
      await withCheckedContinuation {
        (continuation: OperationContinuation) in
        let registration: StartRegistration = lock.withLock { state in
          guard var record = state.invocations[ordinal] else {
            preconditionFailure(
              "A controllable operation invocation must be prepared before use"
            )
          }

          let queuedResult: OperationResult?
          switch record.phase {
          case .prepared:
            queuedResult = nil
          case .queued(let queued):
            queuedResult = queued
          case .pending, .resolved, .finished:
            preconditionFailure(
              "A controllable operation invocation must start exactly once"
            )
          }

          state.startedCount += 1

          var didRecordCancellation = false
          if Task.isCancelled, !record.isCancelled {
            record.isCancelled = true
            state.cancelledCount += 1
            didRecordCancellation = true
          }

          let immediate: OperationResult?
          if didRecordCancellation, let cancellationResult {
            record.phase = .resolved
            immediate = cancellationResult
          } else if let queuedResult {
            record.phase = .resolved
            immediate = queuedResult
          } else if let terminalResult = state.terminalResult {
            record.phase = .resolved
            immediate = terminalResult
          } else {
            record.phase = .pending(continuation)
            immediate = nil
          }

          state.invocations[ordinal] = record
          return StartRegistration(
            didRecordCancellation: didRecordCancellation,
            immediate: immediate,
          )
        }

        started.record()
        if registration.didRecordCancellation {
          cancelled.record()
        }
        if let immediate = registration.immediate {
          continuation.resume(returning: immediate)
        }
      }
    } onCancel: {
      let cancellation: CancellationOutcome = lock.withLock { state in
        guard var record = state.invocations[ordinal] else {
          return CancellationOutcome(didRecordCancellation: false, continuation: nil)
        }

        switch record.phase {
        case .prepared, .queued, .finished:
          // Pre-start cancellation is observed atomically when `run` starts.
          return CancellationOutcome(didRecordCancellation: false, continuation: nil)

        case .pending(let continuation):
          var didRecordCancellation = false
          if !record.isCancelled {
            record.isCancelled = true
            state.cancelledCount += 1
            didRecordCancellation = true
          }
          if cancellationResult != nil {
            record.phase = .resolved
            state.invocations[ordinal] = record
            return CancellationOutcome(
              didRecordCancellation: didRecordCancellation,
              continuation: continuation,
            )
          }
          state.invocations[ordinal] = record
          return CancellationOutcome(
            didRecordCancellation: didRecordCancellation,
            continuation: nil,
          )

        case .resolved:
          var didRecordCancellation = false
          if !record.isCancelled {
            record.isCancelled = true
            state.cancelledCount += 1
            didRecordCancellation = true
            state.invocations[ordinal] = record
          }
          return CancellationOutcome(
            didRecordCancellation: didRecordCancellation,
            continuation: nil,
          )
        }
      }

      if cancellation.didRecordCancellation {
        cancelled.record()
      }
      if let continuation = cancellation.continuation, let cancellationResult {
        continuation.resume(returning: cancellationResult)
      }
    }

    recordFinished(ordinal: ordinal)
    return try result.get()
  }

  /// Waits until at least the requested number of invocations have started.
  public func waitUntilStarted(
    count expectedCount: Int = 1
  ) async throws(CancellationError) {
    try await started.wait(untilEventCount: expectedCount)
  }

  /// Waits until at least the requested number of invocations have cancelled.
  public func waitUntilCancelled(
    count expectedCount: Int = 1
  ) async throws(CancellationError) {
    try await cancelled.wait(untilEventCount: expectedCount)
  }

  /// Waits until at least the requested number of invocations have finished.
  public func waitUntilFinished(
    count expectedCount: Int = 1
  ) async throws(CancellationError) {
    try await finished.wait(untilEventCount: expectedCount)
  }

  /// Resolves one prepared invocation, whether or not it has started.
  public func resolve(
    _ invocation: Invocation<some Sendable>,
    with result: Result<Success, Failure>,
  ) {
    let ordinal = validatedOrdinal(of: invocation)
    let continuation: OperationContinuation? = lock.withLock { state in
      precondition(
        state.terminalResult == nil,
        "A terminal controllable operation cannot be resolved",
      )
      guard var record = state.invocations[ordinal] else {
        preconditionFailure(
          "A controllable operation invocation must be prepared before use"
        )
      }

      switch record.phase {
      case .prepared:
        record.phase = .queued(result)
        state.invocations[ordinal] = record
        return nil

      case .pending(let continuation):
        record.phase = .resolved
        state.invocations[ordinal] = record
        return continuation

      case .queued, .resolved, .finished:
        preconditionFailure(
          "A controllable operation invocation must be resolved exactly once"
        )
      }
    }
    continuation?.resume(returning: result)
  }

  /// Resolves every prepared, running, and future invocation with the same result.
  ///
  /// Invocations that have already finished keep their result. Calling this
  /// method again replaces the result used by later invocations.
  public func resolveAllInvocations(
    with result: Result<Success, Failure>
  ) {
    let continuations: [OperationContinuation] = lock.withLock { state in
      state.terminalResult = result
      var continuations = [OperationContinuation]()
      for ordinal in state.invocations.keys {
        guard var record = state.invocations[ordinal] else { continue }
        switch record.phase {
        case .queued:
          record.phase = .prepared
          state.invocations[ordinal] = record

        case .pending(let continuation):
          record.phase = .resolved
          state.invocations[ordinal] = record
          continuations.append(continuation)

        case .prepared, .resolved, .finished:
          break
        }
      }
      return continuations
    }
    for continuation in continuations {
      continuation.resume(returning: result)
    }
  }

  // MARK: Private

  private typealias OperationResult = Result<Success, Failure>
  private typealias OperationContinuation = CheckedContinuation<OperationResult, Never>

  private enum InvocationPhase: Sendable {
    case prepared
    case queued(OperationResult)
    case pending(OperationContinuation)
    case resolved
    case finished
  }

  private struct InvocationRecord: Sendable {
    var phase = InvocationPhase.prepared
    var isCancelled = false
  }

  private struct State: Sendable {
    var nextOrdinal = 1
    var startedCount = 0
    var cancelledCount = 0
    var finishedCount = 0
    var terminalResult: OperationResult?
    var invocations = [Int: InvocationRecord]()
  }

  private struct StartRegistration {
    let didRecordCancellation: Bool
    let immediate: OperationResult?
  }

  private struct CancellationOutcome {
    let didRecordCancellation: Bool
    let continuation: OperationContinuation?
  }

  private let operationID = UUID()
  private let started = TestEventCounter()
  private let cancelled = TestEventCounter()
  private let finished = TestEventCounter()
  private let lock = OSAllocatedUnfairLock(initialState: State())

  private func validatedOrdinal(
    of invocation: Invocation<some Sendable>
  ) -> Int {
    precondition(
      invocation.operationID == operationID,
      "A controllable operation invocation belongs to its preparing operation",
    )
    return invocation.ordinal
  }

  private func recordFinished(ordinal: Int) {
    let didFinish = lock.withLock { state in
      guard var record = state.invocations[ordinal] else { return false }
      if case .finished = record.phase {
        return false
      }
      record.phase = .finished
      state.finishedCount += 1
      state.invocations[ordinal] = record
      return true
    }
    if didFinish {
      finished.record()
    }
  }
}
