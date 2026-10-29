//
//  RouterPresentationOwnership.swift
//  VISOR
//
//  Created by avdn-dev on 29.10.2026.
//

import Foundation

/// A mounted host owns modal records until its SwiftUI storage is released.
/// Visibility changes, including child pushes and covers, do not end ownership.
@MainActor
package final class RouterPresentationOwnership {

  // MARK: Lifecycle

  package init() { }

  isolated deinit {
    release?()
  }

  // MARK: Package

  package let id = UUID()

  package func attach<Scene: NavigationScene>(
    to router: Router<Scene>,
    onSheetPresentationEnded: @escaping @MainActor (Scene.Sheet) -> Void,
  ) {
    router.registerPresentationOwner(id, onSheetPresentationEnded: onSheetPresentationEnded)
    release = { [router, id] in
      router.releasePresentationOwner(id)
    }
  }

  // MARK: Private

  private var release: (@MainActor () -> Void)?
}
