/// Options that specialise generated stub and spy behaviour.
nonisolated public enum TestDoubleTrait: Sendable {
  /// Generates checked `Sendable` conformance, retaining `@MainActor`
  /// isolation on explicitly MainActor-isolated protocols or using
  /// nonisolated, synchronised storage otherwise.
  case sendable
}
