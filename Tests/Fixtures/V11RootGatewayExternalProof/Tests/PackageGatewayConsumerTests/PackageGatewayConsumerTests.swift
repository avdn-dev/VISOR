import PackageGatewayModels
import SwiftUI
import Testing
import VISOR

// MARK: - PackageGatewayConsumerTests

@Suite("Package ViewModel external boundary")
@MainActor
struct PackageGatewayConsumerTests {
  @Test
  func `Package ViewModel exposes synthesised init, state, bindings, factory, and action sender across targets`() {
    let service = PackageGatewayService(PackageGatewaySnapshot(count: 5, label: "ready"))
    let viewModel = PackageGatewayViewModel(service: service)
    requireViewModel(viewModel)

    #expect(viewModel.state.count == 0)
    viewModel.bindings.note.wrappedValue = "updated"
    #expect(viewModel.state.note == "updated")

    let factory = PackageGatewayViewModel.Factory {
      PackageGatewayViewModel(service: service)
    }
    let sender = PackageGatewayViewModel.ActionSender { _ in nil }
    let screen = PackageGatewayScreen()
    _ = (factory, sender, screen)
  }
}

@MainActor
private func requireViewModel(_: some ViewModel) { }
