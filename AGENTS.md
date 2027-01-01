# VISOR agent guide

## Map

- `Package.swift`: products and dependency boundaries.
- `Sources/VISORObservation`: observation primitives.
- `Sources/VISOR`: ViewModel, SwiftUI ownership, and navigation.
- `Sources/VISORTesting`: observation test support.
- `Sources/VISORTestDoubles`: generated stubs and spies.
- `Sources/VISORMacroSupport`, `Sources/VISORComponentSyntax`: shared SwiftSyntax support for macros and lint rules.
- `Sources/VISORObservationMacros`, `Sources/VISORMacros`, `Sources/VISORTestDoublesMacros`: product-aligned compiler macro targets.
- `Sources/VISORLintRules`: portable checks for source that uses VISOR.
- `Sources/VISORLint` and `Plugins/VISORLintPlugin`: command-line and package entry points.
- `Tests/<Target>Tests`: root tests.
- `Tests/Fixtures/V11Root*ExternalProof`: downstream API-boundary tests and negative access-control / selector / plugin scripts.
- `Sources/VISOR/VISOR.docc`, `Sources/VISORObservation/VISORObservation.docc`, `Sources/VISORTesting/VISORTesting.docc`, `Sources/VISORTestDoubles/VISORTestDoubles.docc`: public DocC catalogues.
- `MIGRATION_*.md`: version-specific upgrade contracts.

## Rules

- Use Australian English in text and code you touch.
- Preserve the four library dependency boundaries (`VISORObservation`, `VISOR`, `VISORTesting`, `VISORTestDoubles`) and their split macro targets. Keep the lint tools in separate targets.
- Keep library targets nonisolated by default (only `VISORTestDoublesTests` enables `NonisolatedNonsendingByDefault`); ViewModels are explicitly `@MainActor`.
- In `Tests/VISORLintTests`, test each new or changed lint rule with code that triggers it and code that passes.
- Verify the rule ID, severity, mode (`--idioms`), and `README.md` rule-table parity (`RuleCatalogueContractTests`).
- Test public and `package` macro or access-level changes through the relevant external fixture as well as root tests.
- Use SwiftPM's normal `.build` directory (or `agent-build --` when using shared build slots) and Xcode's default DerivedData.
- Do not run simulator tests; this repository has no simulator test suite.
- Use one-line Conventional Commit messages.
- Update the relevant README, DocC catalogue, or migration guide when behaviour changes. Use `<doc:...>` links inside `.docc` catalogues rather than raw relative `.md` links.
- Keep non-migration documentation version-neutral. Describe current behaviour; put version-specific changes and upgrade instructions in migration guides.

## Validate

Use focused `swift test` filters while iterating. `scripts/validate.sh` also supports targeted subcommands (`root <debug|release|all>`, `external <debug|release|all> <package-path>`, `api`, and `documentation`), and `root release|all` runs the Airbnb SwiftFormat/SwiftLint check. Before handoff, run:

```sh
scripts/validate.sh
```
