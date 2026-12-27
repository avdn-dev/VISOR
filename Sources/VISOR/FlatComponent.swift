import SwiftUI

// MARK: - _FlatComponent

/// The generated conformance separates SwiftUI's mounted body from the body
/// evaluated on a prepared copy.
@MainActor
public protocol _FlatComponent: View {
  associatedtype _MountedContent: View

  func _visorMount() -> _MountedContent
}

extension _FlatComponent {
  public var body: _FlatHost<Self> {
    _FlatHost(component: self)
  }
}

// MARK: - _FlatHost

@MainActor
public struct _FlatHost<Component: _FlatComponent>: View {

  public var body: some View {
    component._visorMount()
  }

  let component: Component

}

// MARK: - LazyViewModelStatus

/// Available to persistent controls, including while the model is unavailable.
@MainActor
public struct LazyViewModelStatus<Model: ViewModel> {
  public init(state: Model.State?, send: ViewModelActionSender<Model>) {
    self.state = state
    self.send = send
  }

  public let state: Model.State?
  public let send: ViewModelActionSender<Model>
}

// MARK: - _PreparedSlot

/// Value storage only. The prepared copy receives a snapshot of the inputs for
/// this render. A retained callback can retain those inputs, never the lifetime.
@MainActor
@propertyWrapper
public struct _PreparedSlot<Model: ViewModel> {

  // MARK: Lifecycle

  public init() { }

  // MARK: Public

  public var wrappedValue: (
    viewModel: Model,
    state: Model.State,
    bindings: ViewModelBindings<Model>,
    send: ViewModelActionSender<Model>,
  ) {
    get {
      guard let value else {
        preconditionFailure(
          "\(Model.self) has no prepared inputs on this value. Use the view body for model state, inputs in init and status in the toolbar."
        )
      }
      return value
    }
    set { value = newValue }
  }

  // MARK: Fileprivate

  fileprivate var hasInputs: Bool {
    value != nil
  }

  // MARK: Private

  private var value: (
    viewModel: Model,
    state: Model.State,
    bindings: ViewModelBindings<Model>,
    send: ViewModelActionSender<Model>,
  )?
}

// MARK: - _ComponentBody

/// Carries either the original component for mounting or its already prepared content.
/// The builder is non-escaping. Only the prepared child invokes it.
@MainActor
public struct _ComponentBody<Component: View, Content: View>: View {

  // MARK: Lifecycle

  public init(
    _ inputs: _PreparedSlot<some ViewModel>,
    or component: Component,
    @ViewBuilder content: () -> Content,
  ) {
    if inputs.hasInputs {
      phase = .prepared(content())
    } else {
      phase = .unprepared(component)
    }
  }

  // MARK: Public

  public var body: some View {
    switch phase {
    case .unprepared(let component):
      component
    case .prepared(let content):
      content
    }
  }

  // MARK: Private

  private enum Phase {
    case unprepared(Component)
    case prepared(Content)
  }

  private let phase: Phase
}
