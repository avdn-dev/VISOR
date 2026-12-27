// Created by avdn-dev.

/// Synchronous cleanup for a production observation owner that claimed this model.
/// VISOR invokes this once when that owner ends. A later claim can end separately.
/// Observation failure can withdraw prepared content while the owner remains alive.
/// Keep visibility-scoped work in the prepared view's task.
/// A covered tab, a paused generation and a rejected duplicate are not owner exits.
/// Release resources synchronously. The root task may already be cancelled.
/// Another owner cannot claim this model until cleanup returns and observation joins.
@MainActor
public protocol ViewModelOwnerCleanup: AnyObject {
  func viewModelOwnerDidEnd()
}
