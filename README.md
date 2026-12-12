# LaunchTaskKit

LaunchTaskKit is a lightweight Swift launch-task scheduler with macro-based automatic registration. It supports synchronous main-actor tasks, tracked asynchronous tasks, lifecycle phases, priorities, run-loop idle scheduling, and launch-source enrichment.

## Requirements

- iOS 15.0+
- macOS 12.0+
- Swift 6.0+

## Swift Package Manager

SwiftPM is the only supported integration. For the instance API in this checkout, use a local package and link the `LaunchTaskKit` product.

```swift
.package(path: "../LaunchTaskKit")
```

Each target using the macro must enable `-enable-experimental-feature SymbolLinkageMarkers` in Other Swift Flags or add `swiftSettings: [.enableExperimentalFeature("SymbolLinkageMarkers")]`. SwiftPM builds the macro from source. Link and load each participating module before calling `start()`. Discovery reads `__DATA_CONST,__launch_task` outside the dyld shared cache.

## Phase shortcuts

Each shortcut fixes the phase and shares registration, signature checks and Fix-its with `@LaunchTaskEntry(phase: ...)`. Omit parentheses for synchronous MainActor execution with the defaults. All five accept `id`, `execution`, `priority` and `dependencies`.

| Shortcut | Phase |
| --- | --- |
| `@BootstrapTask` | `.bootstrap` |
| `@LaunchTask` | `.launch` |
| `@ActiveTask` | `.active` |
| `@IdleTask` | `.idle` |
| `@FirstFrameIdleTask` | `.firstFrameIdle` |

```swift
import LaunchTaskKit

@BootstrapTask
struct LoggerTask {
    func launch() { Logger.configure() }
}

@IdleTask(execution: .background, priority: .low)
struct CacheTask {
    nonisolated func launch() async throws {
        try await CacheService.prepare()
    }
}
```

## Migrating from 0.0.x

Replace `LaunchTask` and `AsyncLaunchTask` subclasses with a non-generic struct or final class. Change `override class func launch()` to an instance method. Provide a synchronous, nonthrowing zero-argument initializer. All three signatures support `throws`. The launcher creates the instance at execution time. A service owned by the app should retain long-lived observers.

```swift
import LaunchTaskKit

// AppContracts
extension LaunchTaskID {
    public static let network: Self = "network.configure"
    public static let account: Self = "account.restore"
}

// NetworkKit
@LaunchTaskEntry(id: .network, phase: .bootstrap)
struct NetworkTask {
    func launch() {
        NetworkMonitor.shared.start()
    }
}

// AccountKit
@LaunchTaskEntry(id: .account, phase: .launch, execution: .background, priority: .high, dependencies: [.network])
struct RestoreTask {
    nonisolated func launch() async throws {
        try await AccountService.restore()
    }
}

// App
@LaunchTaskEntry(phase: .launch, execution: .mainActorAsync, priority: 150, dependencies: [.account])
final class ProfileTask {
    func launch() async throws {
        try await ProfileViewModel.shared.refresh()
    }
}
```

Import the shared contracts module in each consumer. The service names above stand for application code. Rename `.head`, `.main`, `.sub` and `.firstScreenIdle` to `.bootstrap`, `.launch`, `.active` and `.firstFrameIdle` respectively. Keep `.idle` unchanged.

## Execution

Pass an enum case directly to `execution`. The macro adds the selected protocol conformance and offers a Fix-it for a missing method. Public types need public methods.

| execution | Instance method | Scheduling |
| --- | --- | --- |
| `.mainActor` (default) | `func launch() throws` | Inline on MainActor, macro adds @MainActor |
| `.mainActorAsync` | `func launch() async throws` | Asynchronous on MainActor, macro adds @MainActor |
| `.background` | `nonisolated func launch() async throws` | Task.detached, requires a Sendable task type |

Await the actual work directly. An unawaited inner task can outlive the measurement and release dependents too early. Read the selected mode through `LaunchTaskInfo.execution`.

## Launcher

Keep the launcher on the main actor. Event metadata uses `LaunchTaskID` and `LaunchTaskPriority`. Use `.rawValue` for String and Int values.

```swift
let launcher = Launcher { event in
    switch event {
    case .taskFinished(let result):
        print(result.task.identifier, result.queueDuration, result.duration)
    case .taskSkipped(let task, let reason):
        print(task.identifier, reason)
    default:
        break
    }
}
launcher.start()                    // .bootstrap, .launch, .idle
launcher.updateSource(.shortcut("compose"))
// When the host first becomes active
launcher.trigger(.active)
// After the host confirms the first frame, dispatch on the next idle turn
launcher.trigger(.firstFrameIdle)
```

- Each phase opens once per run. Source updates do not restart tasks. Idle phases share one dispatch per main run-loop idle turn.
- A task waits for its phase and every dependency to succeed. Trigger later phases explicitly or their dependents will keep waiting. Independent tasks continue.
- IDs accept string literals and default to the reflected type name. The first duplicate wins. Missing dependencies and cycles emit `.taskSkipped` before dispatch. Failed and skipped tasks skip their descendants.
- Ready tasks in a phase dispatch by descending priority, then registration order. Use `.high` (100), `.normal` (default 0), `.low` (-100) or an integer literal. Priority does not set Swift TaskPriority or guarantee completion order.
- Offsets are seconds since start. `queueDuration` measures dispatch to execution. `duration` covers initialization through return or throw, including suspension. Dependency waits precede dispatch.
- `reset()` stops pending dispatches, requests cancellation and discards late results. Check cancellation before side effects. The next start scans again.

## Tests and releases

Use Python 3.11+, Xcode, xcbeautify and an iOS simulator. GitHub Actions gates numeric release tags on both suites.

```sh
python3 Scripts/test.py macros
python3 Scripts/test.py ios
```

## License

[MIT](LICENSE)
