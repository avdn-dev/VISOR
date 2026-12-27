import SwiftUI

/// Creates a view model lazily and presents the component after preparation.
///
/// Write a normal SwiftUI `body`. The prepared component supplies `state`,
/// `bindings`, `send` and `viewModel`. Use inputs in initialisers, `pendingContent`
/// and `failureContent`. A private `toolbar(_ status: Status)` receives optional
/// `status.state` and a guarded `status.send` throughout preparation.
///
/// ```swift
/// @LazyViewModel(LibraryViewModel.self)
/// struct LibraryView: View {
///   var body: some View {
///     LibraryContent(state: state, send: send)
///   }
///
///   private var pendingContent: some View { ProgressView() }
/// }
/// ```
///
/// A sender returns `nil` when dispatch is unavailable. A binding stops
/// accepting writes when its observation generation ends. Use those values for
/// escaping callbacks. Direct methods on `viewModel` have no automatic guard.
///
/// Covering the view retains ownership. A pause policy withdraws prepared
/// content until fresh source snapshots reconcile. Removing the owner ends
/// observation. Use `ViewModelOwnerCleanup` for synchronous final cleanup.
@attached(extension, conformances: _FlatComponent, View)
@attached(memberAttribute)
@attached(
  member,
  names: named(Body),
  named(Status),
  named(bindings),
  named(viewModel),
  named(_visorInputs),
  named(_VisorPrepared),
  named(_visorMount),
  named(state),
  named(send),
  named(_visorPresentation),
  named(_visorScenePhase)
)
public macro LazyViewModel<VM: ViewModel>(
  _ viewModelType: VM.Type,
  observationPolicy: ObservationPolicy = .alwaysObserving,
) = #externalMacro(module: "VISORMacros", type: "LazyViewModelMacro")

/// Guards the authored getter. The component macro supplies the first statement’s source position.
@attached(body)
public macro _PreparedViewBody(file: String = "", line: Int = 1, column: Int = 1) =
  #externalMacro(module: "VISORMacros", type: "PreparedViewBodyMacro")
