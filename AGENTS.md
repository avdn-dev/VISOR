# VISOR agent guide

## Map

- `Package.swift`: products and dependency boundaries.
- `Sources/VISORObservation`: observation primitives.
- `Sources/VISOR`: ViewModel, SwiftUI ownership, and navigation.
- `Sources/VISORTesting`: observation test support.
- `Sources/VISORTestDoubles`: generated stubs and spies.
- `Sources/VISORMacros`: macros shared by the products above.
- `Sources/VISORLintRules`: portable checks for source that uses VISOR.
- `Sources/VISORLint` and `Plugins/VISORLintPlugin`: command-line and package entry points.
- `Tests/<Target>Tests`: root tests.
- `Tests/Fixtures/V11Root*ExternalProof`: downstream API-boundary tests.
- `Sources/VISOR/VISOR.docc`: architecture and behavioural documentation.
- `MIGRATION_*.md`: version-specific upgrade contracts.

## Rules

- Use Australian English in text and code you touch.
- Preserve the four library dependency boundaries. Keep the lint tools in separate targets.
- In `Tests/VISORLintTests`, test each new or changed lint rule with code that triggers it and code that passes.
- Verify the rule ID, severity and whether the rule requires `--idioms`.
- Test public macro and access-level changes through the relevant external
  fixture as well as root tests.
- Use SwiftPM's normal `.build` directory and Xcode's default DerivedData.
- Do not run simulator tests; this repository has no simulator test suite.
- Use one-line Conventional Commit messages.
- Update the relevant README, DocC, or migration guide when behaviour changes.
- Keep non-migration documentation version-neutral. Describe current behaviour;
  put version-specific changes and upgrade instructions in migration guides.

## Validate

Use focused `swift test` filters while iterating. Before handoff, run:

```sh
scripts/validate.sh
```
