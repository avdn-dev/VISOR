//
//  RouterPresentationOwnershipTests.swift
//  VISORTests
//
//  Created by avdn-dev on 29.10.2026.
//

import Testing
@testable import VISOR

@MainActor
struct RouterPresentationOwnershipTests {
  @Test
  func `Navigation and visibility changes keep the sheet presented`() throws {
    let router = Router<SingleStackTestScene>()
    router.activate()
    let ownership = RouterPresentationOwnership()
    var ended = [TestSheet]()
    ownership.attach(to: router) { ended.append($0) }
    router.present(sheet: .preferences)
    let child = try #require(router.sheetPresentation?.router)
    child.push(.nested)
    child.navigationPath = []
    router.activate()
    router.deactivate()
    #expect(ended.isEmpty)
    #expect(router.presentingSheet == .preferences)
    withExtendedLifetime(ownership) { }
  }

  @Test
  func `Native and programmatic dismissal each end a sheet once`() {
    let router = Router<SingleStackTestScene>()
    router.activate()
    let ownership = RouterPresentationOwnership()
    var ended = [TestSheet]()
    ownership.attach(to: router) { ended.append($0) }
    router.present(sheet: .preferences)
    router.sheetPresentation = nil
    router.dismissSheet()
    #expect(ended == [.preferences])
    router.present(sheet: .profile)
    router.dismissSheet()
    router.sheetPresentation = nil
    #expect(ended == [.preferences, .profile])
    withExtendedLifetime(ownership) { }
  }

  @Test
  func `Replacement ends only the outgoing sheet identity`() throws {
    let router = Router<IdentifiedPresentationTestScene>()
    router.activate()
    let ownership = RouterPresentationOwnership()
    var ended = [IdentifiedTestSheet]()
    ownership.attach(to: router) { ended.append($0) }
    router.present(sheet: .editor(documentID: "first", revision: 1))
    let child = try #require(router.sheetPresentation?.router)
    child.push(.nested)
    router.present(sheet: .editor(documentID: "first", revision: 2))
    #expect(ended.isEmpty)
    #expect(router.sheetPresentation?.router === child)
    router.present(sheet: .editor(documentID: "second", revision: 1))
    #expect(ended == [.editor(documentID: "first", revision: 2)])
    router.present(fullScreen: .reader(documentID: "reader", revision: 1))
    #expect(ended == [
      .editor(documentID: "first", revision: 2),
      .editor(documentID: "second", revision: 1),
    ])
    withExtendedLifetime(ownership) { }
  }

  @Test
  func `Owner removal ends nested presentations even when their Routers are retained`() throws {
    let root = Router<TestScene>()
    var rootOwnership: RouterPresentationOwnership? = RouterPresentationOwnership()
    rootOwnership?.attach(to: root) { _ in }
    let tab = root.childRouter(for: .home)
    let tabOwnership = RouterPresentationOwnership()
    var ended = [TestSheet]()
    tabOwnership.attach(to: tab) { ended.append($0) }
    tab.present(sheet: .preferences)
    let child = try #require(tab.sheetPresentation?.router)
    let childOwnership = RouterPresentationOwnership()
    childOwnership.attach(to: child) { ended.append($0) }
    child.push(.nested)
    child.present(sheet: .profile)
    rootOwnership = nil
    #expect(ended == [.profile, .preferences])
    #expect(tab.presentingSheet == nil)
    #expect(child.presentingSheet == nil)
    tab.dismissSheet()
    #expect(ended.count == 2)
    withExtendedLifetime((tabOwnership, childOwnership)) { }
  }

  @Test
  func `An outgoing modal child cannot dismiss its replacement`() throws {
    let router = Router<SingleStackTestScene>()
    router.activate()
    router.present(sheet: .preferences)
    let oldSheet = try #require(router.sheetPresentation?.router)
    router.present(sheet: .profile)
    #expect(!oldSheet.dismissSheet())
    #expect(router.presentingSheet == .profile)
    let currentSheet = try #require(router.sheetPresentation?.router)
    #expect(currentSheet.dismissSheet())
    router.present(fullScreen: .onboarding)
    let oldFullScreen = try #require(router.fullScreenPresentation?.router)
    router.present(fullScreen: .tutorial)
    #expect(!oldSheet.dismissFullScreen())
    #expect(!oldFullScreen.dismissFullScreen())
    #expect(router.presentingFullScreen == .tutorial)
    let currentFullScreen = try #require(router.fullScreenPresentation?.router)
    #expect(currentFullScreen.dismissFullScreen())
    // Keep only the nested Router so replacing the sheet releases its parent.
    let nestedFullScreen = try {
      router.present(sheet: .preferences)
      let sheet = try #require(router.sheetPresentation?.router)
      sheet.present(fullScreen: .onboarding)
      return try #require(sheet.fullScreenPresentation?.router)
    }()
    router.present(sheet: .profile)
    #expect(nestedFullScreen.parent == nil)
    #expect(!nestedFullScreen.dismissSheet())
    #expect(router.presentingSheet == .profile)
    router.present(fullScreen: .tutorial)
    #expect(!nestedFullScreen.dismissFullScreen())
    nestedFullScreen.present(sheet: .preferences)
    #expect(router.presentingFullScreen == .tutorial)
  }

  @Test
  func `A retired host cannot release a newer host`() {
    let router = Router<SingleStackTestScene>()
    router.activate()
    var old: RouterPresentationOwnership? = RouterPresentationOwnership()
    old?.attach(to: router) { _ in Issue.record("Retired callback") }
    let current = RouterPresentationOwnership()
    var ended = [TestSheet]()
    current.attach(to: router) { ended.append($0) }
    router.present(sheet: .profile)
    old = nil
    #expect(router.presentingSheet == .profile)
    #expect(ended.isEmpty)
    router.dismissSheet()
    #expect(ended == [.profile])
    withExtendedLifetime(current) { }
  }
}
