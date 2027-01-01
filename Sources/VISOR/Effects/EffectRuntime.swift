import Foundation
import os

// MARK: - _AnyEffectJob

@MainActor
protocol _AnyEffectJob: AnyObject, Sendable {
  var id: UUID { get }
  var cancellation: _EffectCancellation { get }

  func start()
  func cancel(_ reason: _EffectCancellationReason)
  func wait() async
}

// MARK: - _EffectJob

@MainActor
final class _EffectJob<Output: Sendable>: _AnyEffectJob {

  // MARK: Lifecycle

  init(
    operation: @escaping @MainActor @Sendable (EffectContext) async throws -> Output,
    receive: (@MainActor @Sendable (Result<Output, any Error>) -> Void)?,
    receivesFailures: Bool,
    willFinish: @escaping @MainActor @Sendable (UUID) -> Void,
    didFinish: @escaping @MainActor @Sendable (UUID) -> Void,
  ) {
    lifecycle = .pending(operation: operation, receive: receive, waiters: [])
    self.receivesFailures = receivesFailures
    self.willFinish = willFinish
    self.didFinish = didFinish
    cancellation.onCancel { [weak self] in
      Task { @MainActor [weak self] in
        self?.finishIfPendingCancellation()
      }
    }
  }

  // MARK: Internal

  let id = UUID()
  let cancellation = _EffectCancellation()

  var result: EffectOutcome<Output> {
    get async {
      if case .completed(let outcome) = lifecycle { return outcome }
      return await withCheckedContinuation { appendWaiter($0) }
    }
  }

  func wait() async {
    _ = await result
  }

  func start() {
    guard case .pending(let operation, let receive, let waiters) = lifecycle else { return }
    guard cancellation.isCurrent else {
      finish(.failure(CancellationError()))
      return
    }
    lifecycle = .running(receive: receive, waiters: waiters)
    let context = EffectContext(cancellation: cancellation)
    let task = Task { @MainActor in
      let result: Result<Output, any Error>
      do {
        try context.checkCancellation()
        result = .success(try await operation(context))
      } catch {
        result = .failure(error)
      }
      finish(result)
    }
    cancellation.install(task: task)
  }

  func cancel(_ reason: _EffectCancellationReason) {
    cancellation.cancel(reason)
    finishIfPendingCancellation()
  }

  func reject() {
    finish(.failure(EffectQueueFullError()))
  }

  // MARK: Private

  private enum Lifecycle {
    case pending(
      operation: @MainActor @Sendable (EffectContext) async throws -> Output,
      receive: (@MainActor @Sendable (Result<Output, any Error>) -> Void)?,
      waiters: [CheckedContinuation<EffectOutcome<Output>, Never>],
    )
    case running(
      receive: (@MainActor @Sendable (Result<Output, any Error>) -> Void)?,
      waiters: [CheckedContinuation<EffectOutcome<Output>, Never>],
    )
    case finishing(
      waiters: [CheckedContinuation<EffectOutcome<Output>, Never>]
    )
    case completed(EffectOutcome<Output>)
  }

  private static var logger: Logger {
    Logger(subsystem: "VISOR", category: "Effects")
  }

  private var lifecycle: Lifecycle
  private let willFinish: @MainActor @Sendable (UUID) -> Void
  private let didFinish: @MainActor @Sendable (UUID) -> Void
  private let receivesFailures: Bool

  private func appendWaiter(_ continuation: CheckedContinuation<EffectOutcome<Output>, Never>) {
    switch lifecycle {
    case .pending(let operation, let receive, var waiters):
      waiters.append(continuation)
      lifecycle = .pending(operation: operation, receive: receive, waiters: waiters)

    case .running(let receive, var waiters):
      waiters.append(continuation)
      lifecycle = .running(receive: receive, waiters: waiters)

    case .finishing(var waiters):
      waiters.append(continuation)
      lifecycle = .finishing(waiters: waiters)

    case .completed(let outcome):
      continuation.resume(returning: outcome)
    }
  }

  private func finishIfPendingCancellation() {
    guard case .pending = lifecycle, !cancellation.isCurrent else { return }
    finish(.failure(CancellationError()))
  }

  private func finish(_ result: Result<Output, any Error>) {
    let receive: (@MainActor @Sendable (Result<Output, any Error>) -> Void)?
    let initialWaiters: [CheckedContinuation<EffectOutcome<Output>, Never>]
    switch lifecycle {
    case .pending(_, let pendingReceive, let waiters):
      receive = pendingReceive
      initialWaiters = waiters

    case .running(let runningReceive, let waiters):
      receive = runningReceive
      initialWaiters = waiters

    case .finishing, .completed:
      return
    }

    lifecycle = .finishing(waiters: initialWaiters)
    let reason = cancellation.finish()
    let completed: EffectOutcome<Output> =
      switch reason {
      case .cancelled: .cancelled
      case .superseded: .superseded
      case nil:
        switch result {
        case .success(let output): .success(output)
        case .failure(let error) where error is CancellationError:
          .cancelled
        case .failure(let error): .failure(error)
        }
      }

    // Release capacity and cancellation tracking before synchronous delivery so
    // bounded serial receivers can chain follow-up submissions, while keeping
    // currentID reserved until delivery completes.
    willFinish(id)

    // Cancellation is claimed before delivery. Replacement and delivery both
    // run on MainActor with no suspension between this check and the callback.
    switch completed {
    case .success, .failure:
      if let receive {
        receive(result)
      }
      if case .failure = completed, receive == nil || !receivesFailures {
        Self.logger.error("Managed effect failed without a receiver; inspect its completion handle.")
      }

    case .cancelled, .superseded:
      break
    }

    let waiters: [CheckedContinuation<EffectOutcome<Output>, Never>] =
      if case .finishing(let currentWaiters) = lifecycle {
        currentWaiters
      } else {
        []
      }
    lifecycle = .completed(completed)
    for continuation in waiters { continuation.resume(returning: completed) }
    didFinish(id)
  }
}

// MARK: - _EffectRuntime

/// The public owner never appears in a running task's capture graph. Releasing
/// it releases this runtime and cancels all outstanding jobs, including queued
/// jobs whose handles are retained elsewhere.
@MainActor
final class _EffectRuntime {

  // MARK: Lifecycle

  init(policy: Policy) {
    self.policy = policy
  }

  deinit {
    for cancellation in cancellations.values { cancellation.cancel(.cancelled) }
  }

  // MARK: Internal

  enum Policy {
    case latest
    case serial(capacity: Int?)
    case concurrent
  }

  var pendingCount: Int {
    pending.count
  }

  func submit<Output: Sendable>(
    operation: @escaping @MainActor @Sendable (EffectContext) async throws -> Output,
    receivesFailures: Bool = true,
    receive: (@MainActor @Sendable (Result<Output, any Error>) -> Void)? = nil,
  ) -> EffectHandle<Output> {
    let job = _EffectJob(
      operation: operation,
      receive: receive,
      receivesFailures: receivesFailures,
      willFinish: { [weak self] id in
        self?.releaseSlot(id)
      },
      didFinish: { [weak self] id in
        self?.finished(id)
      },
    )
    let handle = EffectHandle(job: job)
    if case .serial(let capacity) = policy, let capacity, jobs.count >= capacity {
      job.reject()
      return handle
    }
    jobs[job.id] = job
    cancellations[job.id] = job.cancellation
    switch policy {
    case .latest:
      let previous = currentID.flatMap { jobs[$0] }
      currentID = job.id
      // Cancellation handlers can submit newer work synchronously. Publish
      // this invocation first and preserve any re-entrant replacement.
      previous?.cancel(.superseded)
      job.start()

    case .concurrent:
      job.start()

    case .serial:
      pending.append(job.id)
      startNext()
    }
    return handle
  }

  func cancelAll() {
    for job in Array(jobs.values) { job.cancel(.cancelled) }
  }

  /// Joins a snapshot of submissions, without following future submissions.
  func finish() async {
    let snapshot = Array(jobs.values)
    for job in snapshot { await job.wait() }
  }

  // MARK: Private

  private let policy: Policy
  private var jobs = [UUID: any _AnyEffectJob]()
  private var cancellations = [UUID: _EffectCancellation]()
  private var currentID: UUID?
  private var pending = _EffectPendingQueue()

  private func releaseSlot(_ id: UUID) {
    jobs[id] = nil
    cancellations[id] = nil
    if case .serial = policy {
      pending.remove(id)
    }
  }

  private func finished(_ id: UUID) {
    jobs[id] = nil
    cancellations[id] = nil
    if currentID == id { currentID = nil }
    if case .serial = policy {
      pending.remove(id)
      startNext()
    }
  }

  private func startNext() {
    guard currentID == nil else { return }
    while let id = pending.popFirst() {
      guard let job = jobs[id] else { continue }
      currentID = id
      job.start()
      break
    }
  }
}
