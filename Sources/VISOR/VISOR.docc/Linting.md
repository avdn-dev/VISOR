# Linting

Check Swift source files for VISOR lifecycle, observation, navigation, and testing traps with `visor-lint`.

## Overview

VISOR ships a SwiftSyntax-based static checker as both a SwiftPM command plugin (`visor-lint`) and a standalone command-line executable. Both tools inspect authored Swift files without modifying them.

Run the command plugin from any package that depends on VISOR:

```sh
swift package visor-lint
```

The default mode runs correctness errors and high-signal reliability warnings. Pass `--idioms` when reviewing or refactoring code to enable additional idiomatic suggestions:

```sh
swift package visor-lint --idioms
```

Without explicit path arguments, the plugin pipes every `.swift` file in the package's Swift source and test targets to one `visor-lint` process, which analyses files in parallel and emits deterministically sorted diagnostics. Pass relative file or directory paths after options to check a subset of the package.

For Xcode projects or CI pipelines without a SwiftPM consumer manifest, run the executable directly from a VISOR checkout:

```sh
swift run --package-path /path/to/VISOR visor-lint --idioms /path/to/App /path/to/AppTests
```

## Command-line options

Pass options before path arguments (or use `--` to separate options from paths):

| Option | Effect |
|---|---|
| `--idioms` | Enable additional idiom suggestions alongside default checks |
| `--strict`, `--warnings-as-errors` | Exit with status `1` on warnings as well as errors |
| `--format <text\|json>` | Emit compiler-style lines (`text`, default) or a JSON array of findings (`json`) |
| `--exclude <pattern>` | Skip paths matching a glob or path segment (repeatable) |
| `--only <rule[,rule...]>` | Run only the named rule IDs (repeatable) |
| `--disable <rule[,rule...]>` | Skip the named rule IDs (repeatable) |
| `--paths-file <file\|->` | Read newline-separated file or directory paths from a file or standard input |
| `--list-rules` | Print every catalogued rule ID, severity, and mode (supports `--format json`) |
| `--version`, `--help`, `-h` | Print version or usage information and exit (under `swift package visor-lint`, pass `--` first, e.g. `swift package visor-lint -- --help`) |

## Exit codes and output

- Diagnostics are written to standard output (`<path>:<line>:<column>: <severity>: <message> [<rule-id>]` in text mode, or a JSON array in JSON mode).
- Usage, path, and file-read errors are written to standard error.
- For the standalone `visor-lint` executable:
  - Exit status `0` indicates no failing findings (or warnings only when `--strict` is not set).
  - Exit status `1` indicates at least one error finding (or at least one warning under `--strict`).
  - Exit status `2` indicates invalid arguments, an unknown rule ID, a missing path, or an unreadable file.
- When invoked via `swift package visor-lint`, SwiftPM reports any non-zero tool status as a plugin error and exits with status `1`.

## Scope and limitations

`visor-lint` inspects each file syntactically with SwiftSyntax:

- A file is checked only when its text mentions `VISOR` and its imports directly reference `VISOR`, `VISORObservation`, `VISORTesting`, or `VISORTestDoubles`.
- Because analysis is single-file and syntactic, type aliases, re-exported imports, declarations in other files, and indirect helper calls can require compiler checks or human review.
- Keep running the compiler, macro diagnostics, and Swift Testing alongside `visor-lint`.

## Rule categories

Rules are divided into three groups:

- **Errors** fail the command in both default and `--idioms` modes. They catch lifecycle and correctness defects such as recursive `@StateBinding` dispatch, `await model.handle(_:)` calls without `.wait()`, direct State mutations in SwiftUI views, unretained `Router` instances, unstructured `Task` creation in action handlers or `@Reaction` methods, empty `pendingContent`, unstable modal IDs, invalid effect or history capacities, and direct use of underscored VISOR macro bridges.
- **Default warnings** run in both modes without failing the command (unless `--strict` is set). They highlight reliability and testing risks such as misplaced lazy presentation hooks, manual observation loops, unjoined action effects, queued State rereads, stale effect commits, unbounded `waitUntil` calls, and polling or `Task.sleep` inside `observe` scopes.
- **Idiom warnings** run only with `--idioms` (or when explicitly enabled via `--only`). They suggest tighter VISOR patterns such as passing `ActionSender`, using synthesised initialisation, adopting `LatestEffect`, removing redundant `Task` wrappers around action dispatch, extracting dedicated `View` initialisers for `RouterHost`/`RouterStack` content closures, avoiding direct `Router` access in `@LazyViewModel` views, and marking `handle(_:)` `@discardableResult`.

Run `swift package visor-lint --list-rules` (or `--list-rules --format json`) to inspect the complete, authoritative rule catalogue for the active VISOR release.

## Inline suppressions

To silence a reviewed finding on a specific line, place a line comment immediately above the line (`disable:next`) or on the same line (`disable:this`):

```swift
// visor-lint:disable:next discarded-action-completion - verifies in-flight state
await test.perform { sut.handle(.refresh) }

await test.perform { sut.handle(.refresh) } // visor-lint:disable:this discarded-action-completion - verifies in-flight state
```

Suppression comments accept comma-separated rule IDs and can be stacked above a line. Every suppression must name valid rule IDs; missing or unknown rule IDs report `invalid-suppression`.
