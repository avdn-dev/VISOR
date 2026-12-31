// Created by avdn-dev.

// MARK: - LintRule

public enum LintRule: String, CaseIterable, Sendable {
  case recursiveStateBinding = "recursive-state-binding"
  case effectWaitsForItself = "effect-waits-for-itself"
  case routedFactoryWithoutRouter = "routed-factory-without-router"
  case unstableObservationSource = "unstable-observation-source"
  case unretainedEffectOwner = "unretained-effect-owner"
  case strongEffectOwner = "strong-effect-owner"
  case unstableModalIdentity = "unstable-modal-identity"
  case taskInActionHandler = "task-in-action-handler"
  case unguardedLazyBindings = "unguarded-lazy-bindings"
  case emptyPendingContent = "empty-pending-content"
  case removedReadyContent = "removed-ready-content"
  case earlyLazyAccess = "early-lazy-access"
  case invalidEffectCapacity = "invalid-effect-capacity"
  case serialEffectSelfDependency = "serial-effect-self-dependency"
  case invalidHistoryCapacity = "invalid-history-capacity"
  case expectBeforePerformCompletes = "expect-before-perform-completes"
  case nestedPerform = "nested-perform"
  case nestedObservationOfSameModel = "nested-observation-of-same-model"
  case duplicateExactChange = "duplicate-exact-change"

  case misplacedLazyPresentation = "misplaced-lazy-presentation"
  case manualModelObservation = "manual-model-observation"
  case preferDeclarativeObservation = "prefer-declarative-observation"
  case preferStateBinding = "prefer-state-binding"
  case unjoinedActionEffect = "unjoined-action-effect"
  case queuedStateReread = "queued-state-reread"
  case staleEffectCommit = "stale-effect-commit"
  case unboundedSnapshotWait = "unbounded-snapshot-wait"
  case pollingInObservationTest = "polling-in-observation-test"
  case invalidSuppression = "invalid-suppression"

  case preferActionSender = "prefer-action-sender"
  case preferSynthesisedInitialisation = "prefer-synthesised-initialisation"
  case preferEffectOwner = "prefer-effect-owner"
  case redundantActionCompletion = "redundant-action-completion"
  case preferDirectPerform = "prefer-direct-perform"
  case discardedActionCompletion = "discarded-action-completion"

  // MARK: Public

  public var id: String {
    rawValue
  }

  public var defaultSeverity: LintSeverity {
    switch self {
    case .recursiveStateBinding,
         .effectWaitsForItself,
         .routedFactoryWithoutRouter,
         .unstableObservationSource,
         .unretainedEffectOwner,
         .strongEffectOwner,
         .unstableModalIdentity,
         .taskInActionHandler,
         .unguardedLazyBindings,
         .emptyPendingContent,
         .removedReadyContent,
         .earlyLazyAccess,
         .invalidEffectCapacity,
         .serialEffectSelfDependency,
         .invalidHistoryCapacity,
         .expectBeforePerformCompletes,
         .nestedPerform,
         .nestedObservationOfSameModel,
         .duplicateExactChange:
      .error

    case .misplacedLazyPresentation,
         .manualModelObservation,
         .preferDeclarativeObservation,
         .preferStateBinding,
         .unjoinedActionEffect,
         .queuedStateReread,
         .staleEffectCommit,
         .unboundedSnapshotWait,
         .pollingInObservationTest,
         .invalidSuppression,
         .preferActionSender,
         .preferSynthesisedInitialisation,
         .preferEffectOwner,
         .redundantActionCompletion,
         .preferDirectPerform,
         .discardedActionCompletion:
      .warning
    }
  }

  public var requiresIdioms: Bool {
    switch self {
    case .preferActionSender,
         .preferSynthesisedInitialisation,
         .preferEffectOwner,
         .redundantActionCompletion,
         .preferDirectPerform,
         .discardedActionCompletion:
      true

    default:
      false
    }
  }
}
