# ``VISOR``

Build SwiftUI features around source-owned snapshots, MainActor State, structured observation lifetime, and typed navigation.

## Overview

VISOR (View–Interactor–Service–Observable ViewModel–Router) generates the integration wiring for a testable SwiftUI architecture:

```
View  →  ViewModel  →  Interactor  →  Service
             │           ↑               │
             ↓           └─ ObservationSource
           Router
```

- **View** owns SwiftUI integration. A `@LazyViewModel` component owns one model. Its prepared body renders State and sends actions.
- **ViewModel** is explicitly MainActor and owns one stable, macro-instrumented State instance. It projects service snapshots, handles user actions, and calls its Router when routed.
- **Interactor** optionally coordinates a named use case across services.
- **Service** owns domain or platform state under its natural isolation and publishes stable snapshots.
- **Router** owns typed navigation, presentation, top-level destinations, and deep links.
- **Factory** hides ViewModel construction behind SwiftUI environment injection.

VISOR is split into four products:

| Product | Responsibility |
|---|---|
| `VISORObservation` | `ObservationChannel` and read-only `ObservationSource` capabilities |
| `VISOR` | ViewModel, SwiftUI, navigation, State routing, and generated runtime |
| `VISORTesting` | Swift Testing `observe`/`perform`/`expect` support |
| `VISORTestDoubles` | Independent generated stubs and spies |

There is no umbrella product. Import and link only the capabilities a target uses.

## Topics

### Essentials

- <doc:Architecture>
- ``ViewModel``
- ``ViewModelFactory``
- ``ViewModelActionSender``
- ``LazyViewModelStatus``
- ``ViewModelOwnerCleanup``
- ``Loadable``

### Macros

- ``ViewModel()``
- ``LazyViewModel(_:observationPolicy:)``
- ``Bound(source:)``
- ``Bound(source:selecting:)``
- ``Reaction(source:)``
- ``Reaction(source:selecting:)``
- ``StateBinding(_:)``

### Observation

- <doc:Observation>
- ``ObservationPolicy``

### Navigation

- <doc:Navigation>
- ``Router``
- ``RouterHost``
- ``RouterStack``
- ``NavigationButton``
- ``NavigationScene``
- ``Destination``
- ``DeepLinkRequest``
- ``DeepLinkParser``
- ``DeepLinkParseResult``
- ``DeepLinkOutcome``
- ``DeepLinkConfigurationError``
- ``PushDestination``
- ``SheetDestination``
- ``FullScreenDestination``
- ``PresentableDestination``
- ``RootDestination``
- ``NoModalDestination``
- ``NoRootDestination``

### Action bindings and effects

- <doc:BindingsAndEffects>
- ``ViewModelBindings``
- ``ActionCompletion``
- ``LatestEffect``
- ``SerialEffectQueue``
- ``ConcurrentEffects``
- ``EffectHandle``
- ``EffectOutcome``
- ``EffectContext``
- ``EffectSupersededError``
- ``EffectQueueFullError``

### Async coordination

- ``OneShotLatch``

### Testing and linting

- <doc:Testing>
- <doc:Linting>
