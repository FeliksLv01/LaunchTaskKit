import XCTest
import LaunchTaskKit

@MainActor
private enum RegistrationProbeExecution {
    static var count = 0
}

@LaunchTaskEntry(id: "probe", phase: .active, priority: 73)
public final class RegistrationProbe {
    public func launch() {
        RegistrationProbeExecution.count += 1
    }
}

@MainActor
public func RegistrationProbeCheck() -> Bool {
    RegistrationProbeExecution.count = 0
    var registered = false
    let launcher = Launcher { event in
        if case .taskStarted(let info) = event, info.identifier == "probe" {
            registered = info.phase == .active && info.priority == 73 && info.execution == .mainActor
        }
    }
    launcher.start()
    launcher.trigger(.active)
    launcher.trigger(.active)
    let passed = registered && RegistrationProbeExecution.count == 1
    launcher.reset()
    return passed
}

@MainActor
final class RegistrationTests: XCTestCase {
    func testMacroIsDiscoveredAtRuntime() { XCTAssertTrue(RegistrationProbeCheck()) }
}

private extension LaunchTaskID {
    static let restore: Self = "account.restore"
    static let configure: Self = "network.configure"
}

@MainActor
private enum ProbeLog {
    static var steps: [String] = []
}

@LaunchTaskEntry(id: .restore, phase: .firstFrameIdle, execution: .mainActorAsync, priority: .high, dependencies: [.configure])
private final class RestoreProbe {
    @MainActor init() { ProbeLog.steps.append("init") }

    func launch() async throws {
        MainActor.preconditionIsolated()
        ProbeLog.steps.append("before")
        try await Task.sleep(nanoseconds: 12_000_000)
        ProbeLog.steps.append("after")
    }
}

@LaunchTaskEntry(id: .configure, phase: .firstFrameIdle, execution: .background, priority: .low)
private struct ConfigureProbe {
    nonisolated func launch() async {
        dispatchPrecondition(condition: .notOnQueue(.main))
        await MainActor.run { ProbeLog.steps.append("network") }
    }
}

extension RegistrationTests {
    func testShortcutRegistrationAndDispatch() async {
        let bootstrap = LaunchTaskID(rawValue: String(reflecting: BootstrapShortcut.self))
        let idle = LaunchTaskID(rawValue: String(reflecting: IdleShortcut.self))
        let frame = LaunchTaskID(rawValue: String(reflecting: FrameShortcut.self))
        let expected: [LaunchTaskID: LaunchPhase] = [
            bootstrap: .bootstrap, "shortcut.launch": .launch, "shortcut.active": .active,
            idle: .idle, frame: .firstFrameIdle,
        ]
        let done = expectation(description: "all five shortcuts finished")
        done.expectedFulfillmentCount = expected.count
        var completed: [LaunchTaskID: LaunchPhase] = [:]
        let launcher = Launcher { event in
            guard case .taskFinished(let result) = event, expected[result.task.identifier] != nil else { return }
            let info = result.task
            XCTAssertTrue(result.succeeded)
            if info.identifier == "shortcut.launch" {
                XCTAssertEqual(completed["shortcut.active"], .active)
                XCTAssertEqual(info.dependencies, ["shortcut.active"])
                XCTAssertEqual(info.priority, .high)
                XCTAssertEqual(info.execution, .mainActorAsync)
            } else {
                XCTAssertEqual(info.execution, info.identifier == idle ? .background : .mainActor)
            }
            completed[info.identifier] = info.phase
            done.fulfill()
        }
        launcher.start()
        XCTAssertEqual(completed, [bootstrap: .bootstrap])
        launcher.trigger(.active)
        launcher.trigger(.firstFrameIdle)
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(completed, expected)
        launcher.reset()
    }

    func testAsyncMacrosAreLazyAndWaitForDependenciesAcrossIdleTurns() async {
        ProbeLog.steps = []
        let done = expectation(description: "restore completed")
        var results: [LaunchTaskResult] = []
        let launcher = Launcher { event in
            guard case .taskFinished(let result) = event,
                  result.task.identifier == .configure || result.task.identifier == .restore else { return }
            results.append(result)
            if result.task.identifier == .restore { done.fulfill() }
        }
        launcher.start()
        launcher.trigger(.firstFrameIdle)
        XCTAssertTrue(ProbeLog.steps.isEmpty)
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(ProbeLog.steps, ["network", "init", "before", "after"])
        XCTAssertEqual(results.map(\.task.execution), [.background, .mainActorAsync])
        guard results.count == 2 else { return }
        XCTAssertEqual(results[1].task.priority, .high)
        XCTAssertEqual(results[1].task.dependencies, [.configure])
        XCTAssertGreaterThanOrEqual(results[1].dispatchOffset, results[0].endOffset)
        XCTAssertGreaterThanOrEqual(results[1].startOffset, results[1].dispatchOffset)
        XCTAssertEqual(results[1].queueDuration, results[1].startOffset - results[1].dispatchOffset)
        XCTAssertGreaterThanOrEqual(results[1].duration, 0.01)
        withExtendedLifetime(launcher) {}
    }
}

@BootstrapTask
private struct BootstrapShortcut {
    func launch() { MainActor.preconditionIsolated() }
}

@LaunchTask(id: "shortcut.launch", execution: .mainActorAsync, priority: .high, dependencies: ["shortcut.active"])
private struct LaunchShortcut {
    func launch() async { MainActor.preconditionIsolated() }
}

@ActiveTask(id: "shortcut.active")
private struct ActiveShortcut {
    func launch() {}
}

@IdleTask(execution: .background)
private struct IdleShortcut {
    nonisolated func launch() async {}
}

@FirstFrameIdleTask
private struct FrameShortcut {
    func launch() {}
}
