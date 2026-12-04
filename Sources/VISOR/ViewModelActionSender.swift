// MARK: - ViewModelActionSender

/// Sends a view model's actions from views that do not hold the model.
///
/// `@LazyViewModel` generates one as `send`. Call it from the view's own
/// controls, or pass it down as an ordinary input in place of an action closure:
///
/// ```swift
/// func readyContent(state: PaletteViewModel.State) -> some View {
///   PaletteContent(state: state, send: send)
/// }
///
/// struct PaletteRow: View {
///   let palette: Palette
///   let send: PaletteViewModel.ActionSender
///
///   var body: some View {
///     Button(palette.name) { send(.select(palette.id)) }
///   }
/// }
/// ```
///
/// SwiftUI skips a view whose stored inputs compare as unchanged, and a closure
/// rarely does: `{ send($0) }` captures the view that wrote it, so it changes
/// whenever any of that view's inputs does. A presentation keeps one sender for
/// its lifetime and SwiftUI compares it by identity, so a view that stores it
/// compares as unchanged.
///
/// While the model is unprepared or its observation is paused or torn down, the
/// action is dropped and the call returns `nil`.
///
/// In a preview or a rendering test, create one from a closure:
/// `PaletteRow(palette: .sample, send: .init { _ in nil })`.
@MainActor
public final class ViewModelActionSender<VM: ViewModel> {

  // MARK: Lifecycle

  /// Creates a sender that hands every action to `send`, for previews and tests.
  public init(_ send: @escaping @MainActor (VM.Action) -> ActionCompletion?) {
    self.send = send
  }

  package convenience init(presentation: _LazyViewModelPresentation<VM>) {
    // The presentation owns its sender, so the sender must not retain it back.
    self.init { [weak presentation] action in
      presentation?._visorSend(action)
    }
  }

  // Workaround: Swift 6.2 SIL EarlyPerfInliner crash with -default-isolation MainActor + -O.
  // See Router.swift for details.
  nonisolated deinit { }

  // MARK: Public

  /// Sends `action` to the model, or returns `nil` when the model cannot accept it.
  @discardableResult
  public func callAsFunction(_ action: VM.Action) -> ActionCompletion? {
    send(action)
  }

  // MARK: Private

  private let send: @MainActor (VM.Action) -> ActionCompletion?
}
