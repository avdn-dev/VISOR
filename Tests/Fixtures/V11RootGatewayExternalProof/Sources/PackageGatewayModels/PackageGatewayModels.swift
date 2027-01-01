import Observation
import SwiftUI
import VISOR
import VISORObservation

// MARK: - PackageGatewaySnapshot

package struct PackageGatewaySnapshot: Sendable {
  package init(count: Int, label: String) {
    self.count = count
    self.label = label
  }

  package let count: Int
  package let label: String
}

// MARK: - PackageGatewayService

@MainActor
package final class PackageGatewayService {

  // MARK: Lifecycle

  package init(_ snapshot: PackageGatewaySnapshot) {
    channel = ObservationChannel(snapshot)
  }

  deinit { }

  // MARK: Package

  package var snapshots: ObservationSource<PackageGatewaySnapshot> {
    channel.source
  }

  package func publish(_ snapshot: PackageGatewaySnapshot) {
    channel.publish(snapshot)
  }

  // MARK: Private

  private let channel: ObservationChannel<PackageGatewaySnapshot>
}

// MARK: - PackageGatewayViewModel

@MainActor
@Observable
@ViewModel
package final class PackageGatewayViewModel {
  package final class State {
    @Bound(
      source: \PackageGatewayViewModel.service.snapshots,
      selecting: \PackageGatewaySnapshot.count,
    )
    package var count = 0
    package var note = ""
  }

  package enum Action {
    @StateBinding(\State.note)
    case setNote(String)
  }

  package let service: PackageGatewayService

  @discardableResult
  package func handle(_ action: Action) -> ActionCompletion {
    switch action {
    case .setNote(let note):
      updateState(\.note, to: note)
      return .completed
    }
  }
}

// MARK: - PackageGatewayScreen

@LazyViewModel(PackageGatewayViewModel.self)
package struct PackageGatewayScreen: View {
  package init() { }

  package var body: some View {
    Text(state.note)
  }
}
