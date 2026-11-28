//
//  NavigationButton.swift
//  VISOR
//
//  Created by Anh Nguyen on 17/2/2026.
//

import SwiftUI

/// A convenience button that reads the Router from the environment and performs a navigation action.
public struct NavigationButton<Scene: NavigationScene, Label: View>: View {

  // MARK: Lifecycle

  /// Create a button that pushes a destination.
  public init(
    push destination: Scene.Push,
    @ViewBuilder label: () -> Label,
  ) {
    self.destination = .push(destination)
    self.label = label()
  }

  /// Create a button that presents a sheet.
  public init(
    sheet destination: Scene.Sheet,
    @ViewBuilder label: () -> Label,
  ) {
    self.destination = .sheet(destination)
    self.label = label()
  }

  /// Create a button that presents a destination with full-screen intent.
  public init(
    fullScreen destination: Scene.FullScreen,
    @ViewBuilder label: () -> Label,
  ) {
    self.destination = .fullScreen(destination)
    self.label = label()
  }

  // MARK: Public

  public var body: some View {
    Button {
      router.navigate(to: destination)
    } label: {
      label
    }
  }

  // MARK: Private

  @Environment(Router<Scene>.self) private var router

  private let destination: Destination<Scene>
  private let label: Label
}
