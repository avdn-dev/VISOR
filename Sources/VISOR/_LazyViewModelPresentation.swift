import Observation
import SwiftUI

/// Shared presentation state for a generated lazy view. Public only so macro
/// expansions can retain it; the observation lifetime remains in the host.
@MainActor
@Observable
public final class _LazyViewModelPresentation<VM: ViewModel>: _LazyViewModelStateValue {

  // MARK: Lifecycle

  public init() { }

  deinit { }

  // MARK: Public

  /// One sender for this presentation's lifetime, so a view that stores it
  /// never sees a changed input.
  public var _visorActionSender: ViewModelActionSender<VM> {
    if let actionSender { return actionSender }
    let sender = ViewModelActionSender(presentation: self)
    actionSender = sender
    return sender
  }

  public func _visorState(
    observationPolicy: ObservationPolicy,
    scenePhase: ScenePhase,
  ) -> VM.State? {
    readyModel(isEnabled: observationPolicy._visorIsEnabled(in: scenePhase))?.state
  }

  // MARK: Package

  package private(set) var model: VM?
  package var owner: _ViewModelObservationOwner<VM>?

  /// Whether the observation policy allows content in the current scene phase,
  /// as last evaluated by the content view. The sender and guarded bindings
  /// outlive view updates, so they read this rather than capturing a scene phase.
  @ObservationIgnored package var _visorPolicyIsEnabled = true

  /// Dispatch for the presentation's sender. It reaches the model only while
  /// the policy allows observation and the current owner can expose content.
  @discardableResult
  package func _visorSend(_ action: VM.Action) -> ActionCompletion? {
    readyModel(isEnabled: _visorPolicyIsEnabled)?.handle(action)
  }

  package func prepare(factory: ViewModelFactory<VM>, router: AnyObject?) -> VM {
    if let model { return model }
    let model = factory._visorMakeViewModel(router: router)
    self.model = model
    return model
  }

  /// Reappearance may restore only the owner that still holds this model's
  /// non-releasing lease. Readiness is separate: a paused owner remains valid.
  package func restoreOwner(_ retainedOwner: _ViewModelObservationOwner<VM>, isEnabled: Bool) {
    guard
      let model,
      model._visorObservationOwnership._visorIsActionable(ownerID: ObjectIdentifier(retainedOwner))
    else { return }
    retainedOwner._visorSetEnabled(isEnabled)
    owner = retainedOwner
  }

  package func readyModel(isEnabled: Bool) -> VM? {
    guard let model, let owner, owner._visorCanExposeContent(for: model, isEnabled: isEnabled) else {
      return nil
    }
    return model
  }

  /// The bindings for the owner's current observation generation. One value
  /// serves the whole generation, so views that store it or its bindings
  /// compare as unchanged; a new generation gets a new value, and the old one
  /// keeps rejecting writes.
  package func readyBindings(for model: VM) -> ViewModelBindings<VM> {
    let owner = owner
    let generation = owner?._visorGenerationCount
    if
      let cached = generationBindings, cached.model === model, cached.owner === owner,
      cached.generation == generation
    {
      return cached.bindings
    }
    let bindings = model.bindings._visorGuarded { [weak self, weak owner, weak model] in
      guard let self, let owner, let model, self.owner === owner, owner._visorGenerationCount == generation else {
        return false
      }
      return owner._visorCanExposeContent(for: model, isEnabled: _visorPolicyIsEnabled)
    }
    generationBindings = GenerationBindings(model: model, owner: owner, generation: generation, bindings: bindings)
    return bindings
  }

  // MARK: Private

  private struct GenerationBindings {
    weak var model: VM?
    weak var owner: _ViewModelObservationOwner<VM>?
    let generation: Int?
    let bindings: ViewModelBindings<VM>
  }

  @ObservationIgnored private var actionSender: ViewModelActionSender<VM>?
  @ObservationIgnored private var generationBindings: GenerationBindings?
}
