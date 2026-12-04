import SwiftUI
import VISOR

// MARK: - MainActorSourceBackedView

/// Ordinary `@LazyViewModel` expansion under MainActor-by-default settings.
@LazyViewModel(
  MainActorSourceBackedViewModel.self,
  observationPolicy: .pauseWhenInactive,
)
public struct MainActorSourceBackedView: View {
  public init() { }

  public func readyContent(state: MainActorSourceBackedViewModel.State) -> some View {
    MainActorSourceBackedContent(revision: state.revision, send: send)
  }
}

// MARK: - MainActorSourceBackedContent

/// Stores the generated sender through the model's public `ActionSender` alias.
public struct MainActorSourceBackedContent: View {

  // MARK: Lifecycle

  public init(revision: Int, send: MainActorSourceBackedViewModel.ActionSender) {
    self.revision = revision
    self.send = send
  }

  // MARK: Public

  public var body: some View {
    Text("Revision \(revision)")
  }

  // MARK: Private

  private let revision: Int
  /// The model declares no actions, so the sender is held but never called.
  private let send: MainActorSourceBackedViewModel.ActionSender
}
