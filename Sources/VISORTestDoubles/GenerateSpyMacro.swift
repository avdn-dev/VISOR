/// Generates a spy peer type with call recording.
///
/// Pass ``TestDoubleTrait/sendable`` to generate checked `Sendable`
/// conformance, retaining `@MainActor` ownership on explicitly MainActor-isolated
/// protocols or using nonisolated, lock-backed storage otherwise.
///
/// - Parameter traits: Options that specialise the generated spy.
@attached(peer, names: prefixed(Spy))
public macro GenerateSpy(_ traits: TestDoubleTrait...) = #externalMacro(
  module: "VISORTestDoublesMacros",
  type: "GenerateTestDoublesSpyMacro",
)
