# VISOR gateway boundary proof

This downstream package uses a Swift 6.2 manifest with the Swift 6.4 toolchain. It verifies that the public
`VISORObservation` and `VISOR` APIs compile without package, SPI, or testable
access. It covers nonisolated, MainActor-by-default, and cross-target `package` consumers in debug
and release, including generated State routing, source-backed ViewModels,
`@LazyViewModel`, push-only navigation scenes, and public channel iteration.

`verify-access-control.sh` separately proves that generated descriptor shells
remain usable while Router hierarchy state, recipe, session, source-control,
and erased-field internals remain inaccessible. `verify-lint-plugin.sh` verifies
the downstream `swift package visor-lint` command plugin.

```sh
swift test --package-path Tests/Fixtures/V11RootGatewayExternalProof
swift test -c release --package-path Tests/Fixtures/V11RootGatewayExternalProof
sh Tests/Fixtures/V11RootGatewayExternalProof/verify-access-control.sh
sh Tests/Fixtures/V11RootGatewayExternalProof/verify-lint-plugin.sh
```
