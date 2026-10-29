// Created by avdn-dev on 29.10.2026.

import AppKit
import SwiftUI
import Testing
import VISOR

@MainActor
@Suite(.serialized)
struct RouterPresentationPublicTests {

  // MARK: Internal

  @Test(arguments: [false, true], [false, true])
  func mountedOwnerEndsPresentation(useStack: Bool, removeOwner: Bool) async throws {
    _ = NSApplication.shared
    let router = Router<Scene>()
    var ready = false
    var sheetAppeared = false
    var pushed = false
    var ended = [Scene.Sheet]()
    let root =
      if useStack {
        AnyView(RouterStack(
          router: router,
          onSheetPresentationEnded: { ended.append($0) },
          pushContent: { _ in Text("Detail").onAppear { pushed = true } },
          sheetContent: { _ in Text("Editor").onAppear { sheetAppeared = true } },
          fullScreenContent: { _ in EmptyView() },
        ) { Text("Root").onAppear { ready = true } })
      } else {
        AnyView(RouterHost(
          router: router,
          onSheetPresentationEnded: { ended.append($0) },
          pushContent: { _ in Text("Detail").onAppear { pushed = true } },
          sheetContent: { _ in Text("Editor").onAppear { sheetAppeared = true } },
          fullScreenContent: { _ in EmptyView() },
        ) { Text("Root").onAppear { ready = true } })
      }
    let view = NSHostingView(rootView: root)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
      styleMask: [.titled],
      backing: .buffered,
      defer: false,
    )
    window.isReleasedWhenClosed = false
    window.contentView = view
    window.orderFront(nil)
    defer {
      window.contentView = nil
      window.close()
    }
    try await wait { ready }
    #expect(router.present(sheet: .editor))
    try await wait { sheetAppeared }
    #expect(router.push(.detail))
    try await wait { pushed }
    #expect(ended.isEmpty)
    if removeOwner {
      view.rootView = AnyView(EmptyView())
      view.layoutSubtreeIfNeeded()
    } else {
      #expect(router.dismissSheet())
    }
    try await wait { ended == [.editor] }
    #expect(router.presentingSheet == nil)
    view.rootView = AnyView(EmptyView())
    view.layoutSubtreeIfNeeded()
    #expect(ended == [.editor])
  }

  // MARK: Private

  private nonisolated enum Scene: NavigationScene {
    nonisolated enum Push: PushDestination { case detail }
    nonisolated enum Sheet: String, SheetDestination {
      case editor

      var id: String {
        rawValue
      }
    }
  }

  private func wait(_ condition: () -> Bool) async throws {
    for _ in 0..<500 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(condition())
  }

}
