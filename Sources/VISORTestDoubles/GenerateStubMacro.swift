/// Generates a stub peer type with configurable properties, return values, and throwing results.
///
/// Pass ``TestDoubleTrait/sendable`` to generate checked `Sendable`
/// conformance, retaining `@MainActor` ownership on explicitly MainActor-isolated
/// protocols or using nonisolated, lock-backed storage otherwise.
///
/// - Parameter traits: Options that specialise the generated stub.
@attached(peer, names: prefixed(Stub))
public macro GenerateStub(_ traits: TestDoubleTrait...) = #externalMacro(
  module: "VISORTestDoublesMacros",
  type: "GenerateTestDoublesStubMacro",
)
