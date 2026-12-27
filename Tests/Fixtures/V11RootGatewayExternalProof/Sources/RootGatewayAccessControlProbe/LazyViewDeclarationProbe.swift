// Created by avdn-dev.
import RootGatewayModelsNonisolated
import SwiftUI
import VISOR

#if VISOR_PROBE_LAZY_DECLARATIONS
@LazyViewModel(NonisolatedBindingViewModel.self)
struct LabelledToolbar: View {
  var body: some View {
    Text(state.displayOnly)
  }

  private func toolbar(status: Status) -> some ToolbarContent {
    ToolbarItem { Text(status.state?.displayOnly ?? "Preparing") }
  }
}

@LazyViewModel(NonisolatedBindingViewModel.self)
struct PendingMethod: View {
  var body: some View {
    Text(state.displayOnly)
  }

  private func pendingContent() -> some View {
    ProgressView()
  }
}

@LazyViewModel(NonisolatedBindingViewModel.self)
struct FailureMethod: View {
  var body: some View {
    Text(state.displayOnly)
  }

  private func failureContent() -> some View {
    Text("Unavailable")
  }
}

@LazyViewModel(NonisolatedBindingViewModel.self)
struct ReservedInput: View {
  let state: String

  var body: some View {
    Text(state)
  }
}
#else
@LazyViewModel(NonisolatedBindingViewModel.self)
struct ValidPresentation: View {
  let caption: String

  var body: some View {
    Text(caption + state.displayOnly)
  }

  private static let pendingContent = ProgressView()

  private var failureContent: some View {
    Text("Unavailable")
  }

  private func toolbar(_ status: Status) -> some ToolbarContent {
    ToolbarItem { Text(status.state?.displayOnly ?? "Preparing") }
  }
}
#endif
