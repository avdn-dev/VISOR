import AppKit
import SwiftUI
import Testing
import VISOR

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct RouterPresentationPublicTests {

  // MARK: Internal

  @Test(arguments: [false, true], [false, true])
  func `A mounted owner ends its sheet once`(useStack: Bool, removeOwner: Bool) async {
    _ = NSApplication.shared
    let router = Router<Scene>()
    let ready = OneShotLatch<Void>()
    let sheetAppeared = OneShotLatch<Void>()
    let pushed = OneShotLatch<Void>()
    let sheetEnded = OneShotLatch<Scene.Sheet>()
    var ended = [Scene.Sheet]()
    let root =
      if useStack {
        AnyView(RouterStack(
          router: router,
          onSheetPresentationEnded: {
            ended.append($0)
            sheetEnded.resolve($0)
          },
          pushContent: { _ in Text("Detail").onAppear { pushed.resolve(()) } },
          sheetContent: { _ in Text("Editor").onAppear { sheetAppeared.resolve(()) } },
          fullScreenContent: { _ in EmptyView() },
        ) { Text("Root").onAppear { ready.resolve(()) } })
      } else {
        AnyView(RouterHost(
          router: router,
          onSheetPresentationEnded: {
            ended.append($0)
            sheetEnded.resolve($0)
          },
          pushContent: { _ in Text("Detail").onAppear { pushed.resolve(()) } },
          sheetContent: { _ in Text("Editor").onAppear { sheetAppeared.resolve(()) } },
          fullScreenContent: { _ in EmptyView() },
        ) { Text("Root").onAppear { ready.resolve(()) } })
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
    await ready.wait()
    #expect(router.present(sheet: .editor))
    await sheetAppeared.wait()
    #expect(router.push(.detail))
    await pushed.wait()
    #expect(ended.isEmpty)
    if removeOwner {
      view.rootView = AnyView(EmptyView())
      view.layoutSubtreeIfNeeded()
    } else {
      #expect(router.dismissSheet())
    }
    let endedSheet = await sheetEnded.wait()
    #expect(endedSheet == .editor)
    #expect(ended == [.editor])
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

}
