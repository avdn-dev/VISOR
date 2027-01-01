import os

// MARK: - EffectOutcome

/// The terminal outcome of one managed effect, after its operation unwinds.
public enum EffectOutcome<Output: Sendable>: Sendable {
  case success(Output)
  case failure(any Error)
  case cancelled
  case superseded
}

// MARK: - EffectSupersededError

/// Indicates that a newer invocation replaced the awaited operation.
public struct EffectSupersededError: Error, Equatable, Sendable {
  public init() { }
}

// MARK: - EffectQueueFullError

/// Indicates that a bounded serial queue could not accept another operation.
public struct EffectQueueFullError: Error, Equatable, Sendable {
  public init() { }
}

// MARK: - EffectHandle

/// Identifies one submission, independently of subsequent work on its owner.
///
/// Dropping a handle does not cancel the operation. Waiting does not propagate
/// the waiter's cancellation to the operation. Use `cancel()` explicitly.
@MainActor
public struct EffectHandle<Output: Sendable>: Sendable {

  // MARK: Lifecycle

  init(job: _EffectJob<Output>) {
    self.job = job
  }

  // MARK: Public

  /// A join-only action completion for this exact submission, erasing its output.
  public var completion: ActionCompletion {
    ActionCompletion(handle: self)
  }

  /// Waits for the operation and synchronous delivery to finish.
  public var result: EffectOutcome<Output> {
    get async { await job.result }
  }

  /// Returns the output, or throws the failure, `CancellationError`, or
  /// `EffectSupersededError`. A cancellation request alone does not complete
  /// a running operation; its body must first unwind.
  public func value() async throws -> Output {
    switch await result {
    case .success(let output): return output
    case .failure(let error): throw error
    case .cancelled: throw CancellationError()
    case .superseded: throw EffectSupersededError()
    }
  }

  /// Requests cancellation of this submission only.
  public func cancel() {
    job.cancel(.cancelled)
  }

  // MARK: Private

  private let job: _EffectJob<Output>
}

// MARK: - EffectContext

/// A currentness check for multi-stage latest effects.
///
/// Check after suspension before committing intermediate results. The normal
/// `run(for:operation:receive:)` API performs this check for final delivery.
@MainActor
public struct EffectContext: Sendable {
  init(cancellation: _EffectCancellation) {
    self.cancellation = cancellation
  }

  public var isCurrent: Bool {
    cancellation.isCurrent
  }

  public func checkCancellation() throws {
    guard isCurrent else { throw CancellationError() }
  }

  private let cancellation: _EffectCancellation
}

// MARK: - _EffectCancellationReason

enum _EffectCancellationReason: Sendable {
  case cancelled
  case superseded
}

// MARK: - _EffectCancellation

/// Synchronises deinitialisation with task cancellation and delivery claims.
/// No application code or cancellation handler runs while the lock is held.
final class _EffectCancellation: Sendable {

  // MARK: Internal

  var isCurrent: Bool {
    storage.withLock { state in
      if case .active = state { return true }
      return false
    }
  }

  func install(task: Task<Void, Never>) {
    let shouldCancel = storage.withLock { state in
      guard case .active(_, let onCancel) = state else { return true }
      state = .active(task: task, onCancel: onCancel)
      return false
    }
    if shouldCancel { task.cancel() }
  }

  func onCancel(_ action: @escaping @Sendable () -> Void) {
    let shouldRun = storage.withLock { state in
      switch state {
      case .active(let task, _):
        state = .active(task: task, onCancel: action)
        return false

      case .cancelled:
        return true

      case .finished:
        return false
      }
    }
    if shouldRun { action() }
  }

  func cancel(_ reason: _EffectCancellationReason) {
    let callbacks = storage.withLock { state -> (Task<Void, Never>?, (@Sendable () -> Void)?) in
      guard case .active(let task, let onCancel) = state else { return (nil, nil) }
      state = .cancelled(reason)
      return (task, onCancel)
    }
    callbacks.0?.cancel()
    callbacks.1?()
  }

  func finish() -> _EffectCancellationReason? {
    storage.withLock { state in
      switch state {
      case .active:
        state = .finished(nil)
        return nil

      case .cancelled(let reason):
        state = .finished(reason)
        return reason

      case .finished(let reason):
        return reason
      }
    }
  }

  // MARK: Private

  private enum State: Sendable {
    case active(task: Task<Void, Never>?, onCancel: (@Sendable () -> Void)?)
    case cancelled(_EffectCancellationReason)
    case finished(_EffectCancellationReason?)
  }

  private let storage = OSAllocatedUnfairLock(initialState: State.active(task: nil, onCancel: nil))
}
