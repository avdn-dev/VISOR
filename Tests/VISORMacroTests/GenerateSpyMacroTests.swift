//
//  GenerateSpyMacroTests.swift
//  VISOR
//
//  Created by Anh Nguyen on 18/2/2026.
//

import SwiftSyntaxMacros
import Testing

#if canImport(VISORTestDoublesMacros) && canImport(VISORObservationMacros)
import VISORObservationMacros
import VISORTestDoublesMacros

private let testMacros: [String: Macro.Type] = [
  "GenerateSpy": GenerateTestDoublesSpyMacro.self,
  "DefaultValue": DefaultValueMacro.self,
  "DefaultReturn": DefaultValueMacro.self,
  "ObservationState": ObservationStateMacro.self,
  "ObservationStateRequirements": ObservationStateRequirementsMacro.self,
]

// MARK: - GenerateSpyMacroTests

@Suite("GenerateSpy Macro")
struct GenerateSpyMacroTests {

  @Test
  func `Generates setter-backed Observation State`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      @ObservationStateRequirements
      protocol PlaybackService {
        @ObservationState(initial: PlaybackSnapshot.stopped, observedAs: .values)
        var playback: PlaybackSnapshot { get }
      }
      """,
      expandedSource: """
        protocol PlaybackService {
          var playback: PlaybackSnapshot { get }

            nonisolated var playbackValues: VISORObservation.ObservationSource<PlaybackSnapshot> {
                get
            }
        }

        @Observable
        final class SpyPlaybackService: PlaybackService {
          @ObservationIgnored
          nonisolated private let _playbackObservationChannel = VISORObservation.ObservationChannel<PlaybackSnapshot>(PlaybackSnapshot.stopped)
          nonisolated var playbackValues: VISORObservation.ObservationSource<PlaybackSnapshot> {
            _playbackObservationChannel.source
          }
          var playback: PlaybackSnapshot {
            get {
              access(keyPath: \\.playback)
              return _playbackObservationChannel.source.currentSnapshot()
            }
            set {
              withMutation(keyPath: \\.playback) {
                _playbackObservationChannel.publish(newValue)
              }
            }
          }
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Observation State with a custom type requires a double baseline`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      @ObservationStateRequirements
      protocol PlaybackService {
        @ObservationState
        var playback: PlaybackSnapshot { get }
      }
      """,
      expandedSource: """
        protocol PlaybackService {
          var playback: PlaybackSnapshot { get }

            nonisolated var playbackSnapshots: VISORObservation.ObservationSource<PlaybackSnapshot> {
                get
            }
        }
        """,
      diagnostics: [
        DiagnosticSpec(
          message:
          "@GenerateSpy cannot generate observation State 'playback' because 'PlaybackSnapshot' has no inferred baseline; supply @ObservationState(initial:) or @DefaultValue",
          line: 1,
          column: 1,
        )
      ],
      macros: testMacros,
    )
  }

  @Test
  func `Generates spy with properties and methods`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol DataService {
        var items: [Item] { get }
        func fetch() async throws -> [Item]
        func save(_ item: Item) async throws
      }
      """,
      expandedSource: """
        protocol DataService {
          var items: [Item] { get }
          func fetch() async throws -> [Item]
          func save(_ item: Item) async throws
        }

        @Observable
        final class SpyDataService: DataService {
          var items: [Item] = []
          // -- fetch --
          @ObservationIgnored
          var fetchCallCount = 0
          var fetchResult: Result<[Item], any Error> = .success([])
          @ObservationIgnored
          var fetchImplementation: (() async throws -> [Item])?
          func fetch() async throws -> [Item] {
            fetchCallCount += 1
            calls.append(.fetch)
            if let fetchImplementation {
              return try await fetchImplementation()
            }
            return try fetchResult.get()
          }
          // -- save --
          @ObservationIgnored
          var saveCallCount = 0
          @ObservationIgnored
          var saveReceivedItem: Item?
          @ObservationIgnored
          var saveReceivedInvocations: [Item] = []
          var saveResult: Result<Void, any Error> = .success(())
          @ObservationIgnored
          var saveImplementation: ((Item) async throws -> Void)?
          func save(_ item: Item) async throws {
            saveCallCount += 1
            saveReceivedItem = item
            saveReceivedInvocations.append(item)
            calls.append(.save(item: item))
            if let saveImplementation {
              try await saveImplementation(item)
              return
            }
            try saveResult.get()
          }
          enum Call {
            case fetch
            case save(item: Item)
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Preserves typed throws in generated spy`() {
    assertMacroExpansionSwiftTesting(
      """
      enum OperationError: Error {
        case failed
      }
      enum FetchError: Error {
        case failed
      }

      @GenerateSpy
      protocol TypedThrowingService {
        func perform() throws(OperationError)
        @DefaultReturn("value") func fetchValue() async throws(FetchError) -> String
      }
      """,
      expandedSource: """
        enum OperationError: Error {
          case failed
        }
        enum FetchError: Error {
          case failed
        }
        protocol TypedThrowingService {
          func perform() throws(OperationError)
          func fetchValue() async throws(FetchError) -> String
        }

        @Observable
        final class SpyTypedThrowingService: TypedThrowingService {
          // -- perform --
          @ObservationIgnored
          var performCallCount = 0
          var performResult: Result<Void, OperationError> = .success(())
          @ObservationIgnored
          var performImplementation: (() throws(OperationError) -> Void)?
          func perform() throws(OperationError) {
            performCallCount += 1
            calls.append(.perform)
            if let performImplementation {
              try performImplementation()
              return
            }
            try performResult.get()
          }
          // -- fetchValue --
          @ObservationIgnored
          var fetchValueCallCount = 0
          var fetchValueResult: Result<String, FetchError> = .success("value")
          @ObservationIgnored
          var fetchValueImplementation: (() async throws(FetchError) -> String)?
          func fetchValue() async throws(FetchError) -> String {
            fetchValueCallCount += 1
            calls.append(.fetchValue)
            if let fetchValueImplementation {
              return try await fetchValueImplementation()
            }
            return try fetchValueResult.get()
          }
          enum Call {
            case perform
            case fetchValue
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Generates spy for void methods`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol LogService {
        func log(message: String)
        func reset()
      }
      """,
      expandedSource: """
        protocol LogService {
          func log(message: String)
          func reset()
        }

        @Observable
        final class SpyLogService: LogService {
          // -- log --
          @ObservationIgnored
          var logCallCount = 0
          @ObservationIgnored
          var logReceivedMessage: String?
          @ObservationIgnored
          var logReceivedInvocations: [String] = []
          @ObservationIgnored
          var logImplementation: ((String) -> Void)?
          func log(message: String) {
            logCallCount += 1
            logReceivedMessage = message
            logReceivedInvocations.append(message)
            calls.append(.log(message: message))
            logImplementation?(message)
          }
          // -- reset --
          @ObservationIgnored
          var resetCallCount = 0
          @ObservationIgnored
          var resetImplementation: (() -> Void)?
          func reset() {
            resetCallCount += 1
            calls.append(.reset)
            resetImplementation?()
          }
          enum Call {
            case log(message: String)
            case reset
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Generates spy with multiple parameters`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol SearchService {
        func search(query: String, limit: Int) async throws -> [String]
      }
      """,
      expandedSource: """
        protocol SearchService {
          func search(query: String, limit: Int) async throws -> [String]
        }

        @Observable
        final class SpySearchService: SearchService {
          // -- search --
          @ObservationIgnored
          var searchCallCount = 0
          @ObservationIgnored
          var searchReceivedArguments: (query: String, limit: Int)?
          @ObservationIgnored
          var searchReceivedInvocations: [(query: String, limit: Int)] = []
          var searchResult: Result<[String], any Error> = .success([])
          @ObservationIgnored
          var searchImplementation: ((String, Int) async throws -> [String])?
          func search(query: String, limit: Int) async throws -> [String] {
            searchCallCount += 1
            searchReceivedArguments = (query, limit)
            searchReceivedInvocations.append((query, limit))
            calls.append(.search(query: query, limit: limit))
            if let searchImplementation {
              return try await searchImplementation(query, limit)
            }
            return try searchResult.get()
          }
          enum Call {
            case search(query: String, limit: Int)
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Generates spy with an anonymous parameter`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol EventRecording {
        func record(_: Int, argument1: String)
      }
      """,
      expandedSource: """
        protocol EventRecording {
          func record(_: Int, argument1: String)
        }

        @Observable
        final class SpyEventRecording: EventRecording {
          // -- record --
          @ObservationIgnored
          var recordCallCount = 0
          @ObservationIgnored
          var recordReceivedArguments: (argument1Generated: Int, argument1: String)?
          @ObservationIgnored
          var recordReceivedInvocations: [(argument1Generated: Int, argument1: String)] = []
          @ObservationIgnored
          var recordImplementation: ((Int, String) -> Void)?
          func record(_ argument1Generated: Int, argument1: String) {
            recordCallCount += 1
            recordReceivedArguments = (argument1Generated, argument1)
            recordReceivedInvocations.append((argument1Generated, argument1))
            calls.append(.record(argument1Generated: argument1Generated, argument1: argument1))
            recordImplementation?(argument1Generated, argument1)
          }
          enum Call {
            case record(argument1Generated: Int, argument1: String)
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Generates spy with escaped parameter identifiers`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol KeywordRecording {
        func store(`repeat` `default`: String)
      }
      """,
      expandedSource: """
        protocol KeywordRecording {
          func store(`repeat` `default`: String)
        }

        @Observable
        final class SpyKeywordRecording: KeywordRecording {
          // -- store --
          @ObservationIgnored
          var storeCallCount = 0
          @ObservationIgnored
          var storeReceivedDefault: String?
          @ObservationIgnored
          var storeReceivedInvocations: [String] = []
          @ObservationIgnored
          var storeImplementation: ((String) -> Void)?
          func store(`repeat` `default`: String) {
            storeCallCount += 1
            storeReceivedDefault = `default`
            storeReceivedInvocations.append(`default`)
            calls.append(.store(default: `default`))
            storeImplementation?(`default`)
          }
          enum Call {
            case store(default: String)
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Generates spy with optional and fatalError for unknown return type`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol ThemeService {
        func currentTheme() -> Theme
        @DefaultReturn(Theme.system) func preferredTheme() -> Theme
        @DefaultReturn(User.guest) func loadUser() throws -> User
      }
      """,
      expandedSource: """
        protocol ThemeService {
          func currentTheme() -> Theme
          func preferredTheme() -> Theme
          func loadUser() throws -> User
        }

        @Observable
        final class SpyThemeService: ThemeService {
          // -- currentTheme --
          @ObservationIgnored
          var currentThemeCallCount = 0
          var currentThemeReturnValue: Theme?
          @ObservationIgnored
          var currentThemeImplementation: (() -> Theme)?
          func currentTheme() -> Theme {
            currentThemeCallCount += 1
            calls.append(.currentTheme)
            if let currentThemeImplementation {
              return currentThemeImplementation()
            }
            guard let value = currentThemeReturnValue else {
                fatalError("Configure currentThemeReturnValue before calling currentTheme()")
            }
            return value
          }
          // -- preferredTheme --
          @ObservationIgnored
          var preferredThemeCallCount = 0
          var preferredThemeReturnValue: Theme = Theme.system
          @ObservationIgnored
          var preferredThemeImplementation: (() -> Theme)?
          func preferredTheme() -> Theme {
            preferredThemeCallCount += 1
            calls.append(.preferredTheme)
            if let preferredThemeImplementation {
              return preferredThemeImplementation()
            }
            return preferredThemeReturnValue
          }
          // -- loadUser --
          @ObservationIgnored
          var loadUserCallCount = 0
          var loadUserResult: Result<User, any Error> = .success(User.guest)
          @ObservationIgnored
          var loadUserImplementation: (() throws -> User)?
          func loadUser() throws -> User {
            loadUserCallCount += 1
            calls.append(.loadUser)
            if let loadUserImplementation {
              return try loadUserImplementation()
            }
            return try loadUserResult.get()
          }
          enum Call {
            case currentTheme
            case preferredTheme
            case loadUser
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      diagnostics: [
        DiagnosticSpec(
          message: #"@GenerateSpy: Custom types without known defaults use implicitly unwrapped optionals for properties and fatalError for methods. Use @DefaultValue for properties or @DefaultReturn for method returns."#,
          line: 1,
          column: 1,
          severity: .note,
        )
      ],
      macros: testMacros,
    )
  }

  @Test
  func `Generates spy for empty protocol`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol EmptyService {
      }
      """,
      expandedSource: """
        protocol EmptyService {
        }

        @Observable
        final class SpyEmptyService: EmptyService {

        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Uses IUO for unknown property types`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol ThemeService {
        var currentTheme: Theme { get }
      }
      """,
      expandedSource: """
        protocol ThemeService {
          var currentTheme: Theme { get }
        }

        @Observable
        final class SpyThemeService: ThemeService {
          var currentTheme: Theme! = nil
        }
        """,
      diagnostics: [
        DiagnosticSpec(
          message: #"@GenerateSpy: Custom types without known defaults use implicitly unwrapped optionals for properties and fatalError for methods. Use @DefaultValue for properties or @DefaultReturn for method returns."#,
          line: 1,
          column: 1,
          severity: .note,
        )
      ],
      macros: testMacros,
    )
  }

  @Test
  func `Generates spy with external label different from internal name`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol ItemService {
        func perform(with item: Item) async throws
      }
      """,
      expandedSource: """
        protocol ItemService {
          func perform(with item: Item) async throws
        }

        @Observable
        final class SpyItemService: ItemService {
          // -- perform --
          @ObservationIgnored
          var performCallCount = 0
          @ObservationIgnored
          var performReceivedItem: Item?
          @ObservationIgnored
          var performReceivedInvocations: [Item] = []
          var performResult: Result<Void, any Error> = .success(())
          @ObservationIgnored
          var performImplementation: ((Item) async throws -> Void)?
          func perform(with item: Item) async throws {
            performCallCount += 1
            performReceivedItem = item
            performReceivedInvocations.append(item)
            calls.append(.perform(item: item))
            if let performImplementation {
              try await performImplementation(item)
              return
            }
            try performResult.get()
          }
          enum Call {
            case perform(item: Item)
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Disambiguates methods with same name but different labels`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol LoadService {
        func load(byId id: String) -> Item
        func load(matching query: String) -> [Item]
      }
      """,
      expandedSource: """
        protocol LoadService {
          func load(byId id: String) -> Item
          func load(matching query: String) -> [Item]
        }

        @Observable
        final class SpyLoadService: LoadService {
          // -- loadById --
          @ObservationIgnored
          var loadByIdCallCount = 0
          @ObservationIgnored
          var loadByIdReceivedId: String?
          @ObservationIgnored
          var loadByIdReceivedInvocations: [String] = []
          var loadByIdReturnValue: Item?
          @ObservationIgnored
          var loadByIdImplementation: ((String) -> Item)?
          func load(byId id: String) -> Item {
            loadByIdCallCount += 1
            loadByIdReceivedId = id
            loadByIdReceivedInvocations.append(id)
            calls.append(.load(id: id))
            if let loadByIdImplementation {
              return loadByIdImplementation(id)
            }
            guard let value = loadByIdReturnValue else {
                fatalError("Configure loadByIdReturnValue before calling load()")
            }
            return value
          }
          // -- loadMatching --
          @ObservationIgnored
          var loadMatchingCallCount = 0
          @ObservationIgnored
          var loadMatchingReceivedQuery: String?
          @ObservationIgnored
          var loadMatchingReceivedInvocations: [String] = []
          var loadMatchingReturnValue: [Item] = []
          @ObservationIgnored
          var loadMatchingImplementation: ((String) -> [Item])?
          func load(matching query: String) -> [Item] {
            loadMatchingCallCount += 1
            loadMatchingReceivedQuery = query
            loadMatchingReceivedInvocations.append(query)
            calls.append(.load(query: query))
            if let loadMatchingImplementation {
              return loadMatchingImplementation(query)
            }
            return loadMatchingReturnValue
          }
          enum Call {
            case load(id: String)
            case load(query: String)
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      diagnostics: [
        DiagnosticSpec(
          message: #"@GenerateSpy: Custom types without known defaults use implicitly unwrapped optionals for properties and fatalError for methods. Use @DefaultValue for properties or @DefaultReturn for method returns."#,
          line: 1,
          column: 1,
          severity: .note,
        )
      ],
      macros: testMacros,
    )
  }

  @Test
  func `Non-colliding methods keep simple names alongside overloads`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol MixedService {
        func fetch() -> [Item]
        func send(event: String)
        func send(error: any Error)
      }
      """,
      expandedSource: """
        protocol MixedService {
          func fetch() -> [Item]
          func send(event: String)
          func send(error: any Error)
        }

        @Observable
        final class SpyMixedService: MixedService {
          // -- fetch --
          @ObservationIgnored
          var fetchCallCount = 0
          var fetchReturnValue: [Item] = []
          @ObservationIgnored
          var fetchImplementation: (() -> [Item])?
          func fetch() -> [Item] {
            fetchCallCount += 1
            calls.append(.fetch)
            if let fetchImplementation {
              return fetchImplementation()
            }
            return fetchReturnValue
          }
          // -- sendEvent --
          @ObservationIgnored
          var sendEventCallCount = 0
          @ObservationIgnored
          var sendEventReceivedEvent: String?
          @ObservationIgnored
          var sendEventReceivedInvocations: [String] = []
          @ObservationIgnored
          var sendEventImplementation: ((String) -> Void)?
          func send(event: String) {
            sendEventCallCount += 1
            sendEventReceivedEvent = event
            sendEventReceivedInvocations.append(event)
            calls.append(.send(event: event))
            sendEventImplementation?(event)
          }
          // -- sendError --
          @ObservationIgnored
          var sendErrorCallCount = 0
          @ObservationIgnored
          var sendErrorReceivedError: any Error?
          @ObservationIgnored
          var sendErrorReceivedInvocations: [any Error] = []
          @ObservationIgnored
          var sendErrorImplementation: ((any Error) -> Void)?
          func send(error: any Error) {
            sendErrorCallCount += 1
            sendErrorReceivedError = error
            sendErrorReceivedInvocations.append(error)
            calls.append(.send(error: error))
            sendErrorImplementation?(error)
          }
          enum Call {
            case fetch
            case send(event: String)
            case send(error: any Error)
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Public protocol generates public spy`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      public protocol DataService {
        var items: [Item] { get }
        func fetch() async throws -> [Item]
      }
      """,
      expandedSource: """
        public protocol DataService {
          var items: [Item] { get }
          func fetch() async throws -> [Item]
        }

        @Observable
        public final class SpyDataService: DataService {
          public var items: [Item] = []
          // -- fetch --
          @ObservationIgnored
          public var fetchCallCount = 0
          public var fetchResult: Result<[Item], any Error> = .success([])
          @ObservationIgnored
          public var fetchImplementation: (() async throws -> [Item])?
          public func fetch() async throws -> [Item] {
            fetchCallCount += 1
            calls.append(.fetch)
            if let fetchImplementation {
              return try await fetchImplementation()
            }
            return try fetchResult.get()
          }
          public enum Call {
            case fetch
          }
          @ObservationIgnored
          public var calls: [Call] = []
          public init() {
          }
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Package protocol generates package spy`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      package protocol DataService {
        var items: [Item] { get }
        func fetch() async throws -> [Item]
      }
      """,
      expandedSource: """
        package protocol DataService {
          var items: [Item] { get }
          func fetch() async throws -> [Item]
        }

        @Observable
        package final class SpyDataService: DataService {
          package var items: [Item] = []
          // -- fetch --
          @ObservationIgnored
          package var fetchCallCount = 0
          package var fetchResult: Result<[Item], any Error> = .success([])
          @ObservationIgnored
          package var fetchImplementation: (() async throws -> [Item])?
          package func fetch() async throws -> [Item] {
            fetchCallCount += 1
            calls.append(.fetch)
            if let fetchImplementation {
              return try await fetchImplementation()
            }
            return try fetchResult.get()
          }
          package enum Call {
            case fetch
          }
          @ObservationIgnored
          package var calls: [Call] = []
          package init() {
          }
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Fileprivate protocol generates fileprivate spy`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      fileprivate protocol DataService {
        var items: [Item] { get }
        func fetch() async throws -> [Item]
      }
      """,
      expandedSource: """
        fileprivate protocol DataService {
          var items: [Item] { get }
          func fetch() async throws -> [Item]
        }

        @Observable
        fileprivate final class SpyDataService: DataService {
          fileprivate var items: [Item] = []
          // -- fetch --
          @ObservationIgnored
          fileprivate var fetchCallCount = 0
          fileprivate var fetchResult: Result<[Item], any Error> = .success([])
          @ObservationIgnored
          fileprivate var fetchImplementation: (() async throws -> [Item])?
          fileprivate func fetch() async throws -> [Item] {
            fetchCallCount += 1
            calls.append(.fetch)
            if let fetchImplementation {
              return try await fetchImplementation()
            }
            return try fetchResult.get()
          }
          fileprivate enum Call {
            case fetch
          }
          @ObservationIgnored
          fileprivate var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Private protocol generates private spy`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      private protocol DataService {
        var items: [Item] { get }
        func fetch() async throws -> [Item]
      }
      """,
      expandedSource: """
        private protocol DataService {
          var items: [Item] { get }
          func fetch() async throws -> [Item]
        }

        @Observable
        private final class SpyDataService: DataService {
          private var items: [Item] = []
          // -- fetch --
          @ObservationIgnored
          private var fetchCallCount = 0
          private var fetchResult: Result<[Item], any Error> = .success([])
          @ObservationIgnored
          private var fetchImplementation: (() async throws -> [Item])?
          private func fetch() async throws -> [Item] {
            fetchCallCount += 1
            calls.append(.fetch)
            if let fetchImplementation {
              return try await fetchImplementation()
            }
            return try fetchResult.get()
          }
          private enum Call {
            case fetch
          }
          @ObservationIgnored
          private var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Spy property with DefaultValue uses custom default`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol ExtractionService {
        @DefaultValue(ExtractionStatus.idle) var status: ExtractionStatus { get }
        var count: Int { get }
        func reset()
      }
      """,
      expandedSource: """
        protocol ExtractionService {
          var status: ExtractionStatus { get }
          var count: Int { get }
          func reset()
        }

        @Observable
        final class SpyExtractionService: ExtractionService {
          var status: ExtractionStatus = ExtractionStatus.idle
          var count: Int = 0
          // -- reset --
          @ObservationIgnored
          var resetCallCount = 0
          @ObservationIgnored
          var resetImplementation: (() -> Void)?
          func reset() {
            resetCallCount += 1
            calls.append(.reset)
            resetImplementation?()
          }
          enum Call {
            case reset
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Properties-only protocol generates spy without Call enum`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol ConfigService {
        var apiKey: String { get }
        var isEnabled: Bool { get }
      }
      """,
      expandedSource: """
        protocol ConfigService {
          var apiKey: String { get }
          var isEnabled: Bool { get }
        }

        @Observable
        final class SpyConfigService: ConfigService {
          var apiKey: String = ""
          var isEnabled: Bool = false
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Generates spy with generic return type`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol ResultService {
        func execute() -> Result<String, any Error>
      }
      """,
      expandedSource: """
        protocol ResultService {
          func execute() -> Result<String, any Error>
        }

        @Observable
        final class SpyResultService: ResultService {
          // -- execute --
          @ObservationIgnored
          var executeCallCount = 0
          var executeReturnValue: Result<String, any Error>?
          @ObservationIgnored
          var executeImplementation: (() -> Result<String, any Error>)?
          func execute() -> Result<String, any Error> {
            executeCallCount += 1
            calls.append(.execute)
            if let executeImplementation {
              return executeImplementation()
            }
            guard let value = executeReturnValue else {
                fatalError("Configure executeReturnValue before calling execute()")
            }
            return value
          }
          enum Call {
            case execute
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      diagnostics: [
        DiagnosticSpec(
          message: #"@GenerateSpy: Custom types without known defaults use implicitly unwrapped optionals for properties and fatalError for methods. Use @DefaultValue for properties or @DefaultReturn for method returns."#,
          line: 1,
          column: 1,
          severity: .note,
        )
      ],
      macros: testMacros,
    )
  }

  @Test
  func `Generates spy with generic parameter type`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol BatchService {
        func process(_ batch: Set<String>)
      }
      """,
      expandedSource: """
        protocol BatchService {
          func process(_ batch: Set<String>)
        }

        @Observable
        final class SpyBatchService: BatchService {
          // -- process --
          @ObservationIgnored
          var processCallCount = 0
          @ObservationIgnored
          var processReceivedBatch: Set<String>?
          @ObservationIgnored
          var processReceivedInvocations: [Set<String>] = []
          @ObservationIgnored
          var processImplementation: ((Set<String>) -> Void)?
          func process(_ batch: Set<String>) {
            processCallCount += 1
            processReceivedBatch = batch
            processReceivedInvocations.append(batch)
            calls.append(.process(batch: batch))
            processImplementation?(batch)
          }
          enum Call {
            case process(batch: Set<String>)
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Generates spy for generic rethrowing method`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol WorkRunner {
        func run<T>(_ name: String, _ body: () async throws -> T) async rethrows -> T
      }
      """,
      expandedSource: """
        protocol WorkRunner {
          func run<T>(_ name: String, _ body: () async throws -> T) async rethrows -> T
        }

        @Observable
        final class SpyWorkRunner: WorkRunner {
          // -- run --
          @ObservationIgnored
          var runCallCount = 0
          @ObservationIgnored
          var runReceivedName: String?
          @ObservationIgnored
          var runReceivedInvocations: [String] = []
          func run<T>(_ name: String, _ body: () async throws -> T) async rethrows -> T {
            runCallCount += 1
            runReceivedName = name
            runReceivedInvocations.append(name)
            calls.append(.run(name: name))
            return try await body()
          }
          enum Call {
            case run(name: String)
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Generates spy for generic rethrowing method with where clause`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol ConstrainedRunner {
        func run<T>(_ name: String, _ body: () async throws -> T) async rethrows -> T where T: Sendable
      }
      """,
      expandedSource: """
        protocol ConstrainedRunner {
          func run<T>(_ name: String, _ body: () async throws -> T) async rethrows -> T where T: Sendable
        }

        @Observable
        final class SpyConstrainedRunner: ConstrainedRunner {
          // -- run --
          @ObservationIgnored
          var runCallCount = 0
          @ObservationIgnored
          var runReceivedName: String?
          @ObservationIgnored
          var runReceivedInvocations: [String] = []
          func run<T>(_ name: String, _ body: () async throws -> T) async rethrows -> T where T: Sendable {
            runCallCount += 1
            runReceivedName = name
            runReceivedInvocations.append(name)
            calls.append(.run(name: name))
            return try await body()
          }
          enum Call {
            case run(name: String)
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Generates spy for method generic argument storage`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol GenericSink {
        func consume<T>(_ value: T, tag: String)
      }
      """,
      expandedSource: """
        protocol GenericSink {
          func consume<T>(_ value: T, tag: String)
        }

        @Observable
        final class SpyGenericSink: GenericSink {
          // -- consume --
          @ObservationIgnored
          var consumeCallCount = 0
          @ObservationIgnored
          var consumeReceivedArguments: (value: Any, tag: String)?
          @ObservationIgnored
          var consumeReceivedInvocations: [(value: Any, tag: String)] = []
          func consume<T>(_ value: T, tag: String) {
            consumeCallCount += 1
            consumeReceivedArguments = (value, tag)
            consumeReceivedInvocations.append((value, tag))
            calls.append(.consume(value: value, tag: tag))
          }
          enum Call {
            case consume(value: Any, tag: String)
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Generates spy for rethrowing void method`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol VoidRunner {
        func run(_ body: () throws -> Void) rethrows
      }
      """,
      expandedSource: """
        protocol VoidRunner {
          func run(_ body: () throws -> Void) rethrows
        }

        @Observable
        final class SpyVoidRunner: VoidRunner {
          // -- run --
          @ObservationIgnored
          var runCallCount = 0
          func run(_ body: () throws -> Void) rethrows {
            runCallCount += 1
            calls.append(.run)
            try body()
          }
          enum Call {
            case run
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Error when applied to struct`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      struct NotAProtocol {
      }
      """,
      expandedSource: """
        struct NotAProtocol {
        }
        """,
      diagnostics: [
        DiagnosticSpec(message: "@GenerateSpy can only be applied to protocols", line: 1, column: 1, severity: .error)
      ],
      macros: testMacros,
    )
  }

  @Test
  func `Error when applied to class`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      class NotAProtocol {
      }
      """,
      expandedSource: """
        class NotAProtocol {
        }
        """,
      diagnostics: [
        DiagnosticSpec(message: "@GenerateSpy can only be applied to protocols", line: 1, column: 1, severity: .error)
      ],
      macros: testMacros,
    )
  }

  @Test
  func `Error on protocol with associated types`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol HasAssoc {
        associatedtype Item
        func fetch() -> [Item]
      }
      """,
      expandedSource: """
        protocol HasAssoc {
          associatedtype Item
          func fetch() -> [Item]
        }
        """,
      diagnostics: [
        DiagnosticSpec(
          message: "@GenerateSpy does not support protocols with associated types",
          line: 1,
          column: 1,
          severity: .error,
        )
      ],
      macros: testMacros,
    )
  }

  @Test
  func `Error on protocol with static members`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol HasStatic {
        static var shared: String { get }
        func doWork()
      }
      """,
      expandedSource: """
        protocol HasStatic {
          static var shared: String { get }
          func doWork()
        }
        """,
      diagnostics: [
        DiagnosticSpec(
          message: "@GenerateSpy does not support static or class requirements",
          line: 1,
          column: 1,
          severity: .error,
        )
      ],
      macros: testMacros,
    )
  }

  @Test
  func `Error on protocol with subscripts`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol HasSubscript {
        var name: String { get }
        subscript(index: Int) -> String { get }
      }
      """,
      expandedSource: """
        protocol HasSubscript {
          var name: String { get }
          subscript(index: Int) -> String { get }
        }
        """,
      diagnostics: [
        DiagnosticSpec(message: "@GenerateSpy does not support subscript requirements", line: 1, column: 1, severity: .error)
      ],
      macros: testMacros,
    )
  }

  @Test
  func `Single typealias`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol FooService {
        typealias Foo = String
        func processFoo(_ foo: Foo) -> Foo
      }
      """,
      expandedSource: """
        protocol FooService {
          typealias Foo = String
          func processFoo(_ foo: Foo) -> Foo
        }

        @Observable
        final class SpyFooService: FooService {
          // -- processFoo --
          @ObservationIgnored
          var processFooCallCount = 0
          @ObservationIgnored
          var processFooReceivedFoo: FooService.Foo?
          @ObservationIgnored
          var processFooReceivedInvocations: [FooService.Foo] = []
          var processFooReturnValue: FooService.Foo?
          @ObservationIgnored
          var processFooImplementation: ((FooService.Foo) -> FooService.Foo)?
          func processFoo(_ foo: FooService.Foo) -> FooService.Foo {
            processFooCallCount += 1
            processFooReceivedFoo = foo
            processFooReceivedInvocations.append(foo)
            calls.append(.processFoo(foo: foo))
            if let processFooImplementation {
              return processFooImplementation(foo)
            }
            guard let value = processFooReturnValue else {
                fatalError("Configure processFooReturnValue before calling processFoo()")
            }
            return value
          }
          enum Call {
            case processFoo(foo: FooService.Foo)
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      diagnostics: [
        .init(
          message:
          """
          @GenerateSpy: Custom types without known defaults use implicitly unwrapped optionals for properties and fatalError for methods. \
          Use @DefaultValue for properties or @DefaultReturn for method returns.
          """,
          line: 1,
          column: 1,
          severity: .note,
        )
      ],
      macros: testMacros,
    )
  }

  @Test
  func `Generates implementation closure for sync throwing void`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol SaveService {
        func save(_ item: Item) throws
      }
      """,
      expandedSource: """
        protocol SaveService {
          func save(_ item: Item) throws
        }

        @Observable
        final class SpySaveService: SaveService {
          // -- save --
          @ObservationIgnored
          var saveCallCount = 0
          @ObservationIgnored
          var saveReceivedItem: Item?
          @ObservationIgnored
          var saveReceivedInvocations: [Item] = []
          var saveResult: Result<Void, any Error> = .success(())
          @ObservationIgnored
          var saveImplementation: ((Item) throws -> Void)?
          func save(_ item: Item) throws {
            saveCallCount += 1
            saveReceivedItem = item
            saveReceivedInvocations.append(item)
            calls.append(.save(item: item))
            if let saveImplementation {
              try saveImplementation(item)
              return
            }
            try saveResult.get()
          }
          enum Call {
            case save(item: Item)
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Generates implementation closure for async non-throwing void`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol RefreshService {
        func refresh() async
      }
      """,
      expandedSource: """
        protocol RefreshService {
          func refresh() async
        }

        @Observable
        final class SpyRefreshService: RefreshService {
          // -- refresh --
          @ObservationIgnored
          var refreshCallCount = 0
          @ObservationIgnored
          var refreshImplementation: (() async -> Void)?
          func refresh() async {
            refreshCallCount += 1
            calls.append(.refresh)
            if let refreshImplementation {
              await refreshImplementation()
              return
            }
          }
          enum Call {
            case refresh
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Implementation closure records before delegating`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol MotionService {
        func waitForFirstData(timeout: Duration) async -> Bool
      }
      """,
      expandedSource: """
        protocol MotionService {
          func waitForFirstData(timeout: Duration) async -> Bool
        }

        @Observable
        final class SpyMotionService: MotionService {
          // -- waitForFirstData --
          @ObservationIgnored
          var waitForFirstDataCallCount = 0
          @ObservationIgnored
          var waitForFirstDataReceivedTimeout: Duration?
          @ObservationIgnored
          var waitForFirstDataReceivedInvocations: [Duration] = []
          var waitForFirstDataReturnValue: Bool = false
          @ObservationIgnored
          var waitForFirstDataImplementation: ((Duration) async -> Bool)?
          func waitForFirstData(timeout: Duration) async -> Bool {
            waitForFirstDataCallCount += 1
            waitForFirstDataReceivedTimeout = timeout
            waitForFirstDataReceivedInvocations.append(timeout)
            calls.append(.waitForFirstData(timeout: timeout))
            if let waitForFirstDataImplementation {
              return await waitForFirstDataImplementation(timeout)
            }
            return waitForFirstDataReturnValue
          }
          enum Call {
            case waitForFirstData(timeout: Duration)
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Implementation closure for async throwing returning with multiple params`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol SearchService {
        func search(query: String, limit: Int) async throws -> [Result]
      }
      """,
      expandedSource: """
        protocol SearchService {
          func search(query: String, limit: Int) async throws -> [Result]
        }

        @Observable
        final class SpySearchService: SearchService {
          // -- search --
          @ObservationIgnored
          var searchCallCount = 0
          @ObservationIgnored
          var searchReceivedArguments: (query: String, limit: Int)?
          @ObservationIgnored
          var searchReceivedInvocations: [(query: String, limit: Int)] = []
          var searchResult: Result<[Result], any Error> = .success([])
          @ObservationIgnored
          var searchImplementation: ((String, Int) async throws -> [Result])?
          func search(query: String, limit: Int) async throws -> [Result] {
            searchCallCount += 1
            searchReceivedArguments = (query, limit)
            searchReceivedInvocations.append((query, limit))
            calls.append(.search(query: query, limit: limit))
            if let searchImplementation {
              return try await searchImplementation(query, limit)
            }
            return try searchResult.get()
          }
          enum Call {
            case search(query: String, limit: Int)
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Renames implementation closure when name collides with protocol property`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol CollisionService {
        func fetch() -> Item
        var fetchImplementation: Bool { get }
      }
      """,
      expandedSource: """
        protocol CollisionService {
          func fetch() -> Item
          var fetchImplementation: Bool { get }
        }

        @Observable
        final class SpyCollisionService: CollisionService {
          var fetchImplementation: Bool = false
          // -- fetch --
          @ObservationIgnored
          var fetchCallCount = 0
          var fetchReturnValue: Item?
          @ObservationIgnored
          var fetchImplementationClosure: (() -> Item)?
          func fetch() -> Item {
            fetchCallCount += 1
            calls.append(.fetch)
            if let fetchImplementationClosure {
              return fetchImplementationClosure()
            }
            guard let value = fetchReturnValue else {
                fatalError("Configure fetchReturnValue before calling fetch()")
            }
            return value
          }
          enum Call {
            case fetch
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      diagnostics: [
        DiagnosticSpec(
          message: #"@GenerateSpy: Custom types without known defaults use implicitly unwrapped optionals for properties and fatalError for methods. Use @DefaultValue for properties or @DefaultReturn for method returns."#,
          line: 1,
          column: 1,
          severity: .note,
        ),
        DiagnosticSpec(
          message: "@GenerateSpy: 'fetchImplementation' collides with an existing protocol member; using 'fetchImplementationClosure' for the generated implementation closure for 'fetch()'.",
          line: 1,
          column: 1,
          severity: .warning,
        ),
      ],
      macros: testMacros,
    )
  }

  @Test
  func `Renames implementation closure when name collides with protocol method`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol CollisionService {
        func reset()
        func resetImplementation()
      }
      """,
      expandedSource: """
        protocol CollisionService {
          func reset()
          func resetImplementation()
        }

        @Observable
        final class SpyCollisionService: CollisionService {
          // -- reset --
          @ObservationIgnored
          var resetCallCount = 0
          @ObservationIgnored
          var resetImplementationClosure: (() -> Void)?
          func reset() {
            resetCallCount += 1
            calls.append(.reset)
            resetImplementationClosure?()
          }
          // -- resetImplementation --
          @ObservationIgnored
          var resetImplementationCallCount = 0
          @ObservationIgnored
          var resetImplementationImplementation: (() -> Void)?
          func resetImplementation() {
            resetImplementationCallCount += 1
            calls.append(.resetImplementation)
            resetImplementationImplementation?()
          }
          enum Call {
            case reset
            case resetImplementation
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      diagnostics: [
        DiagnosticSpec(
          message: "@GenerateSpy: 'resetImplementation' collides with an existing protocol member; using 'resetImplementationClosure' for the generated implementation closure for 'reset()'.",
          line: 1,
          column: 1,
          severity: .warning,
        )
      ],
      macros: testMacros,
    )
  }

  @Test
  func `Strips escaping from implementation closure and Call enum but preserves in signature`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol CallbackService {
        func register(_ callback: @escaping (String) -> Void)
      }
      """,
      expandedSource: """
        protocol CallbackService {
          func register(_ callback: @escaping (String) -> Void)
        }

        @Observable
        final class SpyCallbackService: CallbackService {
          // -- register --
          @ObservationIgnored
          var registerCallCount = 0
          @ObservationIgnored
          var registerReceivedCallback: ((String) -> Void)?
          @ObservationIgnored
          var registerReceivedInvocations: [((String) -> Void)] = []
          @ObservationIgnored
          var registerImplementation: (((String) -> Void) -> Void)?
          func register(_ callback: @escaping (String) -> Void) {
            registerCallCount += 1
            registerReceivedCallback = callback
            registerReceivedInvocations.append(callback)
            calls.append(.register(callback: callback))
            registerImplementation?(callback)
          }
          enum Call {
            case register(callback: (String) -> Void)
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Strips escaping but preserves Sendable in implementation closure and Call enum`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol HandlerService {
        func handle(_ completion: @escaping @Sendable (String) -> Void)
      }
      """,
      expandedSource: """
        protocol HandlerService {
          func handle(_ completion: @escaping @Sendable (String) -> Void)
        }

        @Observable
        final class SpyHandlerService: HandlerService {
          // -- handle --
          @ObservationIgnored
          var handleCallCount = 0
          @ObservationIgnored
          var handleReceivedCompletion: (@Sendable (String) -> Void)?
          @ObservationIgnored
          var handleReceivedInvocations: [(@Sendable (String) -> Void)] = []
          @ObservationIgnored
          var handleImplementation: ((@Sendable (String) -> Void) -> Void)?
          func handle(_ completion: @escaping @Sendable (String) -> Void) {
            handleCallCount += 1
            handleReceivedCompletion = completion
            handleReceivedInvocations.append(completion)
            calls.append(.handle(completion: completion))
            handleImplementation?(completion)
          }
          enum Call {
            case handle(completion: @Sendable (String) -> Void)
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Generates spy for method with single inout parameter`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol MigratorService {
        func registerMigrations(migrator: inout DatabaseMigrator)
      }
      """,
      expandedSource: """
        protocol MigratorService {
          func registerMigrations(migrator: inout DatabaseMigrator)
        }

        @Observable
        final class SpyMigratorService: MigratorService {
          // -- registerMigrations --
          @ObservationIgnored
          var registerMigrationsCallCount = 0
          @ObservationIgnored
          var registerMigrationsImplementation: ((inout DatabaseMigrator) -> Void)?
          func registerMigrations(migrator: inout DatabaseMigrator) {
            registerMigrationsCallCount += 1
            calls.append(.registerMigrations(migrator: migrator))
            registerMigrationsImplementation?(&migrator)
          }
          enum Call {
            case registerMigrations(migrator: DatabaseMigrator)
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Generates spy for method mixing inout and regular parameters`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol ProcessorService {
        func process(name: String, output: inout String)
      }
      """,
      expandedSource: """
        protocol ProcessorService {
          func process(name: String, output: inout String)
        }

        @Observable
        final class SpyProcessorService: ProcessorService {
          // -- process --
          @ObservationIgnored
          var processCallCount = 0
          @ObservationIgnored
          var processReceivedName: String?
          @ObservationIgnored
          var processReceivedInvocations: [String] = []
          @ObservationIgnored
          var processImplementation: ((String, inout String) -> Void)?
          func process(name: String, output: inout String) {
            processCallCount += 1
            processReceivedName = name
            processReceivedInvocations.append(name)
            calls.append(.process(name: name, output: output))
            processImplementation?(name, &output)
          }
          enum Call {
            case process(name: String, output: String)
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Generates spy for method with only inout parameters in multi-param`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol SwapperService {
        func swap(a: inout Int, b: inout Int)
      }
      """,
      expandedSource: """
        protocol SwapperService {
          func swap(a: inout Int, b: inout Int)
        }

        @Observable
        final class SpySwapperService: SwapperService {
          // -- swap --
          @ObservationIgnored
          var swapCallCount = 0
          @ObservationIgnored
          var swapImplementation: ((inout Int, inout Int) -> Void)?
          func swap(a: inout Int, b: inout Int) {
            swapCallCount += 1
            calls.append(.swap(a: a, b: b))
            swapImplementation?(&a, &b)
          }
          enum Call {
            case swap(a: Int, b: Int)
          }
          @ObservationIgnored
          var calls: [Call] = []
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Rejects an ordinary spy for a concurrent requirement`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy
      protocol Worker {
        @concurrent
        func work() async
      }
      """,
      expandedSource: """
        protocol Worker {
          @concurrent
          func work() async
        }
        """,
      diagnostics: [
        DiagnosticSpec(
          message: "@GenerateSpy requires the '.sendable' trait because 'work()' is @concurrent",
          line: 1,
          column: 1,
          severity: .error,
        )
      ],
      macros: testMacros,
    )
  }

  @Test
  func `Generates lock-backed Sendable spy`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy(.sendable)
      nonisolated protocol EventRecorder: Sendable {
        func record(_ value: Int)
      }
      """,
      expandedSource: """
        nonisolated protocol EventRecorder: Sendable {
          func record(_ value: Int)
        }

        @Observable
        nonisolated final class SpyEventRecorder: EventRecorder, Sendable {
          private struct _Storage: Sendable {
            var recordCallCount: Int = 0
            var recordReceivedValue: Int? = nil
            var recordReceivedInvocations: [Int] = []
            var recordImplementation: (@Sendable (Int) -> Void)? = nil
            var calls: [Call] = []
          }
          @ObservationIgnored
          private let _testDoubleStorage = VISORTestDoubles._TestDoubleStorage(_Storage())
          var recordCallCount: Int {
            get {
              return _testDoubleStorage.withValue {
                  $0.recordCallCount
              }
            }
            set {
              _testDoubleStorage.withMutation(retiring: {
                      $0.recordCallCount
                  }) { state in
                state.recordCallCount = newValue
              }
            }
          }
          var recordReceivedValue: Int? {
            get {
              return _testDoubleStorage.withValue {
                  $0.recordReceivedValue
              }
            }
            set {
              _testDoubleStorage.withMutation(retiring: {
                      $0.recordReceivedValue
                  }) { state in
                state.recordReceivedValue = newValue
              }
            }
          }
          var recordReceivedInvocations: [Int] {
            get {
              return _testDoubleStorage.withValue {
                  $0.recordReceivedInvocations
              }
            }
            set {
              _testDoubleStorage.withMutation(retiring: {
                      $0.recordReceivedInvocations
                  }) { state in
                state.recordReceivedInvocations = newValue
              }
            }
          }
          var recordImplementation: (@Sendable (Int) -> Void)? {
            get {
              return _testDoubleStorage.withValue {
                  $0.recordImplementation
              }
            }
            set {
              _testDoubleStorage.withMutation(retiring: {
                      $0.recordImplementation
                  }) { state in
                state.recordImplementation = newValue
              }
            }
          }
          var calls: [Call] {
            get {
              return _testDoubleStorage.withValue {
                  $0.calls
              }
            }
            set {
              _testDoubleStorage.withMutation(retiring: {
                      $0.calls
                  }) { state in
                state.calls = newValue
              }
            }
          }
          func record(_ value: Int) {
            let recordImplementation = withMutation(keyPath: \\.recordCallCount) {
              withMutation(keyPath: \\.recordReceivedValue) {
                withMutation(keyPath: \\.recordReceivedInvocations) {
                  withMutation(keyPath: \\.calls) {
                    _testDoubleStorage.withMutation(retiring: {
                            $0.recordReceivedValue
                        }) { state in
                      state.recordCallCount += 1
                      state.recordReceivedValue = value
                      state.recordReceivedInvocations.append(value)
                      state.calls.append(.record(value: value))
                      return state.recordImplementation
                    }
                  }
                }
              }
            }
            recordImplementation?(value)
          }
          enum Call: Sendable {
            case record(value: Int)
          }
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Sendable spy preserves concurrent typed throws and inout snapshots`() {
    assertMacroExpansionSwiftTesting(
      """
      enum WorkError: Error {
        case failed
      }

      @GenerateSpy(.sendable)
      protocol Worker: Sendable {
        @DefaultReturn("done")
        @concurrent func work(value: inout Int) async throws(WorkError) -> String
      }
      """,
      expandedSource: """
        enum WorkError: Error {
          case failed
        }
        protocol Worker: Sendable {
          @concurrent func work(value: inout Int) async throws(WorkError) -> String
        }

        @Observable
        nonisolated final class SpyWorker: Worker, Sendable {
          private struct _Storage: Sendable {
            var workCallCount: Int = 0
            var workResult: Result<String, WorkError> = .success("done")
            var workImplementation: (@Sendable (inout Int) async throws(WorkError) -> String)? = nil
            var calls: [Call] = []
          }
          @ObservationIgnored
          private let _testDoubleStorage = VISORTestDoubles._TestDoubleStorage(_Storage())
          var workCallCount: Int {
            get {
              return _testDoubleStorage.withValue {
                  $0.workCallCount
              }
            }
            set {
              _testDoubleStorage.withMutation(retiring: {
                      $0.workCallCount
                  }) { state in
                state.workCallCount = newValue
              }
            }
          }
          var workResult: Result<String, WorkError> {
            get {
              access(keyPath: \\.workResult)
              return _testDoubleStorage.withValue {
                  $0.workResult
              }
            }
            set {
              withMutation(keyPath: \\.workResult) {
                _testDoubleStorage.withMutation(retiring: {
                        $0.workResult
                    }) { state in
                  state.workResult = newValue
                }
              }
            }
          }
          var workImplementation: (@Sendable (inout Int) async throws(WorkError) -> String)? {
            get {
              return _testDoubleStorage.withValue {
                  $0.workImplementation
              }
            }
            set {
              _testDoubleStorage.withMutation(retiring: {
                      $0.workImplementation
                  }) { state in
                state.workImplementation = newValue
              }
            }
          }
          var calls: [Call] {
            get {
              return _testDoubleStorage.withValue {
                  $0.calls
              }
            }
            set {
              _testDoubleStorage.withMutation(retiring: {
                      $0.calls
                  }) { state in
                state.calls = newValue
              }
            }
          }
          @concurrent
          func work(value: inout Int) async throws(WorkError) -> String {
            let _visorValueSnapshot = value
            let (workImplementation, workResult) = withMutation(keyPath: \\.workCallCount) {
              withMutation(keyPath: \\.calls) {
                _testDoubleStorage.withMutation(retiring: { _ in
                        ()
                    }) { state in
                  state.workCallCount += 1
                  state.calls.append(.work(value: _visorValueSnapshot))
                  return (state.workImplementation, state.workResult)
                }
              }
            }
            if let workImplementation {
              return try await workImplementation(&value)
            }
            return try workResult.get()
          }
          enum Call: Sendable {
            case work(value: Int)
          }
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Rejects unconstrained generic values requiring Sendable spy storage`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy(.sendable)
      protocol GenericService: Sendable {
        func consume<T>(_ value: T)
      }
      """,
      expandedSource: """
        protocol GenericService: Sendable {
          func consume<T>(_ value: T)
        }
        """,
      diagnostics: [
        DiagnosticSpec(
          message: "@GenerateSpy(.sendable) cannot record unconstrained generic value 'T' in 'consume()'; constrain it to Sendable",
          line: 1,
          column: 1,
          severity: .error,
        )
      ],
      macros: testMacros,
    )
  }

  @Test
  func `Sendable spies erase constrained generic arguments to any Sendable`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy(.sendable)
      protocol GenericService: Sendable {
        func consume<T: Sendable>(_ value: T)
      }
      """,
      expandedSource: """
        protocol GenericService: Sendable {
          func consume<T: Sendable>(_ value: T)
        }

        @Observable
        nonisolated final class SpyGenericService: GenericService, Sendable {
          private struct _Storage: Sendable {
            var consumeCallCount: Int = 0
            var consumeReceivedValue: (any Sendable)? = nil
            var consumeReceivedInvocations: [(any Sendable)] = []
            var calls: [Call] = []
          }
          @ObservationIgnored
          private let _testDoubleStorage = VISORTestDoubles._TestDoubleStorage(_Storage())
          var consumeCallCount: Int {
            get {
              return _testDoubleStorage.withValue {
                  $0.consumeCallCount
              }
            }
            set {
              _testDoubleStorage.withMutation(retiring: {
                      $0.consumeCallCount
                  }) { state in
                state.consumeCallCount = newValue
              }
            }
          }
          var consumeReceivedValue: (any Sendable)? {
            get {
              return _testDoubleStorage.withValue {
                  $0.consumeReceivedValue
              }
            }
            set {
              _testDoubleStorage.withMutation(retiring: {
                      $0.consumeReceivedValue
                  }) { state in
                state.consumeReceivedValue = newValue
              }
            }
          }
          var consumeReceivedInvocations: [(any Sendable)] {
            get {
              return _testDoubleStorage.withValue {
                  $0.consumeReceivedInvocations
              }
            }
            set {
              _testDoubleStorage.withMutation(retiring: {
                      $0.consumeReceivedInvocations
                  }) { state in
                state.consumeReceivedInvocations = newValue
              }
            }
          }
          var calls: [Call] {
            get {
              return _testDoubleStorage.withValue {
                  $0.calls
              }
            }
            set {
              _testDoubleStorage.withMutation(retiring: {
                      $0.calls
                  }) { state in
                state.calls = newValue
              }
            }
          }
          func consume<T: Sendable>(_ value: T) {
            withMutation(keyPath: \\.consumeCallCount) {
              withMutation(keyPath: \\.consumeReceivedValue) {
                withMutation(keyPath: \\.consumeReceivedInvocations) {
                  withMutation(keyPath: \\.calls) {
                    _testDoubleStorage.withMutation(retiring: {
                            $0.consumeReceivedValue
                        }) { state in
                      state.consumeCallCount += 1
                      state.consumeReceivedValue = value
                      state.consumeReceivedInvocations.append(value)
                      state.calls.append(.consume(value: value))
                    }
                  }
                }
              }
            }
          }
          enum Call: Sendable {
            case consume(value: any Sendable)
          }
        }
        """,
      macros: testMacros,
    )
  }

  @Test
  func `Rejects duplicate Sendable traits`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy(.sendable, .sendable)
      protocol Service {}
      """,
      expandedSource: """
        protocol Service {}
        """,
      diagnostics: [
        DiagnosticSpec(
          message: "@GenerateSpy received duplicate '.sendable' traits",
          line: 1,
          column: 25,
          severity: .error,
        )
      ],
      macros: testMacros,
    )
  }

  @Test
  func `Rejects unsupported test double traits`() {
    assertMacroExpansionSwiftTesting(
      """
      @GenerateSpy(.observable)
      protocol Service {}
      """,
      expandedSource: """
        protocol Service {}
        """,
      diagnostics: [
        DiagnosticSpec(
          message: "@GenerateSpy does not support the 'observable' trait",
          line: 1,
          column: 14,
          severity: .error,
        )
      ],
      macros: testMacros,
    )
  }

}

#endif
