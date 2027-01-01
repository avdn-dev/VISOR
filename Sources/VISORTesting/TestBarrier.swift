import os

// MARK: - TestBarrier

/// A one-shot rendezvous that releases every participant after the expected arrivals.
public actor TestBarrier {

  // MARK: Lifecycle

  public init(participantCount: Int) {
    precondition(participantCount > 0)
    self.participantCount = participantCount
  }

  // MARK: Public

  public var arrivalCount: Int {
    lock.withLock { $0.arrivalCount }
  }

  public var isOpen: Bool {
    lock.withLock { $0.isOpen }
  }

  /// Records an arrival and waits for every expected participant.
  ///
  /// Cancellation before arrival leaves the barrier unchanged. Cancellation
  /// after arrival removes only that participant's wait; its arrival remains
  /// counted so the remaining participants can still open the barrier.
  ///
  /// - Throws: `CancellationError` when the waiting task is cancelled before
  ///   the barrier opens.
  public func arriveAndWait() async throws(CancellationError) {
    guard !Task.isCancelled else { throw CancellationError() }

    let waiterID = nextWaiterID()
    let result = await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: WaitContinuation) in
        let action: ArrivalAction = lock.withLock { state in
          guard !Task.isCancelled else { return .cancelled }
          guard !state.isOpen else { return .alreadyOpen }

          state.arrivalCount += 1
          let readyArrivals = state.takeReadyArrivalContinuations()
          if state.arrivalCount == participantCount {
            state.isOpen = true
            let readyParticipants = state.participantWaiters.map(\.continuation)
            state.participantWaiters.removeAll()
            return .opened(
              participants: readyParticipants,
              arrivals: readyArrivals,
            )
          }

          state.participantWaiters.append(ParticipantWaiter(
            id: waiterID,
            continuation: continuation,
          ))
          return .waiting(arrivals: readyArrivals)
        }

        switch action {
        case .cancelled:
          continuation.resume(returning: .failure(CancellationError()))

        case .alreadyOpen:
          continuation.resume(returning: .success(()))

        case .opened(let participants, let arrivals):
          for arrival in arrivals {
            arrival.resume(returning: .success(()))
          }
          for participant in participants {
            participant.resume(returning: .success(()))
          }
          continuation.resume(returning: .success(()))

        case .waiting(let arrivals):
          for arrival in arrivals {
            arrival.resume(returning: .success(()))
          }
        }
      }
    } onCancel: {
      let continuation: WaitContinuation? = lock.withLock { state in
        guard let index = state.participantWaiters.firstIndex(where: { $0.id == waiterID }) else {
          return nil
        }
        return state.participantWaiters.remove(at: index).continuation
      }
      continuation?.resume(returning: .failure(CancellationError()))
    }
    return try result.get()
  }

  /// Waits until the requested number of participants has arrived.
  ///
  /// - Throws: `CancellationError` when the waiting task is cancelled before
  ///   the requested arrival count is reached.
  public func waitUntilArrived(
    count expectedCount: Int
  ) async throws(CancellationError) {
    try await waitUntilArrived(count: expectedCount, onRegistered: nil)
  }

  // MARK: Internal

  func waitUntilArrived(
    count expectedCount: Int,
    onRegistered: (@Sendable () -> Void)?,
  ) async throws(CancellationError) {
    precondition(expectedCount > 0 && expectedCount <= participantCount)
    guard !Task.isCancelled else { throw CancellationError() }

    let waiterID = nextWaiterID()
    let result = await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: WaitContinuation) in
        let registration: WaitRegistration = lock.withLock { state in
          guard !Task.isCancelled else { return .cancelled }
          guard state.arrivalCount < expectedCount else { return .ready }
          state.arrivalWaiters.append(ArrivalWaiter(
            id: waiterID,
            expectedCount: expectedCount,
            continuation: continuation,
          ))
          return .waiting
        }

        switch registration {
        case .waiting:
          onRegistered?()
        case .ready:
          continuation.resume(returning: .success(()))
        case .cancelled:
          continuation.resume(returning: .failure(CancellationError()))
        }
      }
    } onCancel: {
      let continuation: WaitContinuation? = lock.withLock { state in
        guard let index = state.arrivalWaiters.firstIndex(where: { $0.id == waiterID }) else {
          return nil
        }
        return state.arrivalWaiters.remove(at: index).continuation
      }
      continuation?.resume(returning: .failure(CancellationError()))
    }
    return try result.get()
  }

  // MARK: Private

  private typealias WaitContinuation = CheckedContinuation<WaitResult, Never>
  private typealias WaitResult = Result<Void, CancellationError>

  private struct ParticipantWaiter: Sendable {
    let id: Int
    let continuation: WaitContinuation
  }

  private struct ArrivalWaiter: Sendable {
    let id: Int
    let expectedCount: Int
    let continuation: WaitContinuation
  }

  private struct State: Sendable {
    var arrivalCount = 0
    var isOpen = false
    var nextWaiterID = 1
    var participantWaiters = [ParticipantWaiter]()
    var arrivalWaiters = [ArrivalWaiter]()

    mutating func takeReadyArrivalContinuations() -> [WaitContinuation] {
      let ready = arrivalWaiters
        .filter { arrivalCount >= $0.expectedCount }
        .map(\.continuation)
      arrivalWaiters.removeAll { arrivalCount >= $0.expectedCount }
      return ready
    }
  }

  private enum ArrivalAction {
    case cancelled
    case alreadyOpen
    case opened(participants: [WaitContinuation], arrivals: [WaitContinuation])
    case waiting(arrivals: [WaitContinuation])
  }

  private enum WaitRegistration {
    case waiting
    case ready
    case cancelled
  }

  private let participantCount: Int
  private let lock = OSAllocatedUnfairLock(initialState: State())

  private func nextWaiterID() -> Int {
    lock.withLock { state in
      defer { state.nextWaiterID += 1 }
      return state.nextWaiterID
    }
  }
}
