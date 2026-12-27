import RootGatewayModelsMainActor
import SwiftUI
import Testing
import VISOR

// MARK: - PreferenceRow

@LazyViewModel(MainActorBindingViewModel.self)
public struct PreferenceRow: View {

  // MARK: Lifecycle

  public init(caption: String, expanded: Binding<Bool>) {
    self.caption = caption
    _expanded = expanded
  }

  // MARK: Public

  public var body: some View {
    let title = caption
    Toggle(title, isOn: bindings.isEnabled)
    TextField("Search", text: $query)
    Text(summary)
    Button("Prepare") { _ = viewModel.prepare(1) }
    Button("Reset") { send(.enabledChanged(false)) }
    Toggle("Details", isOn: $expanded)
  }

  // MARK: Internal

  @Binding var expanded: Bool

  let caption: String

  // MARK: Private

  private static let pendingContent = ProgressView("Preparing preferences")
  private static let failureContent = ContentUnavailableView("Preferences unavailable", systemImage: "exclamationmark.triangle")

  @State private var query = ""

  private var summary: String {
    state.displayOnly
  }

  private func toolbar(_ status: Status) -> some ToolbarContent {
    ToolbarItem {
      Button("Enable") { status.send(.enabledChanged(true)) }
        .disabled(status.state == nil)
    }
  }
}

extension PreferenceRow {
  public init(expanded: Binding<Bool>) {
    self.init(caption: "Settings", expanded: expanded)
  }
}

// MARK: - PreferenceLabel

@LazyViewModel(MainActorBindingViewModel.self)
private struct PreferenceLabel: SwiftUI.View {
  let label: String
  let dismiss: () -> Void

  var body: some View {
    Button(label + state.displayOnly, action: dismiss)
  }
}

// MARK: - IsolatedPreferenceRow

@LazyViewModel(MainActorBindingViewModel.self)
private struct IsolatedPreferenceRow: @MainActor View {
  var body: some View {
    Text(state.displayOnly)
  }
}

// MARK: - QualifiedIsolatedPreferenceRow

@LazyViewModel(MainActorBindingViewModel.self)
private struct QualifiedIsolatedPreferenceRow: @MainActor SwiftUI.View {
  var body: some View {
    Text(state.displayOnly)
  }
}

// MARK: - FlatComponentTests

@MainActor
struct FlatComponentTests {

  // MARK: Internal

  @Test
  func `Flat views keep memberwise and public initialisers in a separate package`() {
    let row = PreferenceRow(caption: "Active", expanded: .constant(false))
    let other = PreferenceRow(expanded: .constant(false))
    let label = PreferenceLabel(label: "Enabled", dismiss: { })
    #expect(row.caption == "Active")
    #expect(other.caption == "Settings")
    requireView(row.navigationTitle("Preferences"))
    requireView(other)
    requireView(label)
  }

  @Test
  func `The visible body returns a mountable view before the model is prepared`() {
    let row = PreferenceRow(expanded: .constant(false))
    requireView(row.body)
  }

  @Test
  func `SwiftUI uses the lifecycle host for both explicit conformance spellings`() {
    func bodyType<Component: View>(_: Component.Type) -> ObjectIdentifier {
      ObjectIdentifier(Component.Body.self)
    }

    #expect(bodyType(PreferenceRow.self) == ObjectIdentifier(VISOR._FlatHost<PreferenceRow>.self))
    #expect(bodyType(PreferenceLabel.self) == ObjectIdentifier(VISOR._FlatHost<PreferenceLabel>.self))
  }

  @Test
  func `A MainActor View conformance dispatches body through the lifecycle host`() {
    func bodyType(_ component: some View) -> ObjectIdentifier {
      ObjectIdentifier(type(of: component.body))
    }

    #expect(bodyType(IsolatedPreferenceRow()) == ObjectIdentifier(VISOR._FlatHost<IsolatedPreferenceRow>.self))
    #expect(bodyType(QualifiedIsolatedPreferenceRow()) == ObjectIdentifier(VISOR._FlatHost<QualifiedIsolatedPreferenceRow>.self))
  }

  // MARK: Private

  private func requireView(_: some View) { }
}
