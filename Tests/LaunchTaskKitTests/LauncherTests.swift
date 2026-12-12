import MachO
import XCTest
@testable import LaunchTaskKit

@MainActor
private enum TestExecutionLog {
    static var values: [String] = []
}

private let low = LaunchTaskDescriptor(type: TestExecutionLog.self, id: "low", phase: .launch, body: .mainActor {
    TestExecutionLog.values.append("low")
})

private let high = LaunchTaskDescriptor(type: TestExecutionLog.self, id: "high", phase: .launch, priority: .high, body: .mainActor {
    TestExecutionLog.values.append("high")
})

private actor AsyncExecutionLog {
    static let shared = AsyncExecutionLog()

    private(set) var count = 0

    func record() {
        count += 1
    }

    func reset() {
        count = 0
    }
}

private let tracked = LaunchTaskDescriptor(type: AsyncExecutionLog.self, id: "async", phase: .launch, body: .background {
    await AsyncExecutionLog.shared.record()
})

private enum RestartableTask {
    @MainActor static var work: @Sendable () async throws -> Void = {}
    static let identifier: LaunchTaskID = "restart"
    static let descriptor = LaunchTaskDescriptor(type: Self.self, id: identifier, phase: .launch, body: .background {
        dispatchPrecondition(condition: .notOnQueue(.main))
        try await work()
    })
}

private let idle = LaunchTaskDescriptor(type: TestExecutionLog.self, phase: .idle, body: .mainActor {
    MainActor.preconditionIsolated()
    TestExecutionLog.values.append("idle")
})

@LaunchTaskEntry(phase: .active, priority: 7)
private struct MacroDiscoveredTask {
    @MainActor func launch() {}
}

@MainActor
final class LauncherTests: XCTestCase {
    func testSynchronousTasksExecuteInPriorityOrderAndOnlyOnce() {
        TestExecutionLog.values = []
        let launcher = Launcher(descriptors: [
            low,
            high,
        ])

        launcher.start()
        launcher.trigger(.launch)

        XCTAssertEqual(TestExecutionLog.values, ["high", "low"])
    }

    func testAsyncTaskEmitsTrackedCompletion() async {
        await AsyncExecutionLog.shared.reset()
        let expectation = expectation(description: "async task completed")
        let launcher = Launcher(
            descriptors: [tracked],
            eventHandler: { event in
                guard case .taskFinished(let result) = event,
                      result.task.identifier == "async" else {
                    return
                }
                XCTAssertTrue(result.succeeded)
                expectation.fulfill()
            }
        )

        launcher.start()
        await fulfillment(of: [expectation], timeout: 2)

        let executionCount = await AsyncExecutionLog.shared.count
        XCTAssertEqual(executionCount, 1)
    }

    func testMixedTasksPreserveDispatchOrderAndReportAsyncFailure() async {
        enum Failure: Error { case expected }
        RestartableTask.work = { throw Failure.expected }
        defer { RestartableTask.work = {} }
        TestExecutionLog.values = []
        var started: [LaunchTaskID] = []
        let finished = expectation(description: "async failure reported")
        let launcher = Launcher(descriptors: [
            RestartableTask.descriptor,
            low,
            high,
        ]) { event in
            switch event {
            case .taskStarted(let info):
                started.append(info.identifier)
            case .taskFinished(let result) where result.task.execution == .background:
                XCTAssertFalse(result.succeeded)
                XCTAssertEqual(result.errorType, String(reflecting: Failure.self))
                XCTAssertNotNil(result.errorDescription)
                XCTAssertGreaterThanOrEqual(result.endOffset, result.startOffset)
                finished.fulfill()
            default:
                break
            }
        }
        launcher.start()
        XCTAssertEqual(started, ["high", RestartableTask.identifier, "low"])
        XCTAssertEqual(TestExecutionLog.values, ["high", "low"])
        await fulfillment(of: [finished], timeout: 2)
    }

    func testResetInsideStartEventStopsCurrentAndRemainingTasks() {
        TestExecutionLog.values = []
        weak var current: Launcher?
        var started: [LaunchTaskID] = []
        let launcher = Launcher(descriptors: [
            high,
            low,
        ]) { event in
            if case .taskStarted(let info) = event {
                started.append(info.identifier)
                current?.reset()
            }
        }
        current = launcher
        launcher.start()
        XCTAssertEqual(started, ["high"])
        XCTAssertTrue(TestExecutionLog.values.isEmpty)
    }

    func testResetCancelsOldRunAndOnlyPublishesNewResult() async {
        let started = expectation(description: "old task started")
        let cancelled = expectation(description: "old task observed cancellation")
        let finished = expectation(description: "new task completed")
        RestartableTask.work = {
            started.fulfill()
            do {
                try await Task.sleep(nanoseconds: 30_000_000_000)
            } catch {
                cancelled.fulfill()
                throw error
            }
        }
        defer { RestartableTask.work = {} }
        var results: [LaunchTaskResult] = []
        let launcher = Launcher(descriptors: [RestartableTask.descriptor]) { event in
            MainActor.preconditionIsolated()
            if case .taskFinished(let result) = event {
                results.append(result)
                finished.fulfill()
            }
        }
        launcher.start()
        await fulfillment(of: [started], timeout: 2)
        launcher.reset()
        RestartableTask.work = {}
        launcher.start()
        await fulfillment(of: [cancelled, finished], timeout: 2)
        XCTAssertEqual(results.map(\.succeeded), [true])
    }

    func testIdleWorkIsDeferredAndResetStopsPendingObserver() async {
        TestExecutionLog.values = []
        let finished = expectation(description: "idle task finished")
        let launcher = Launcher(descriptors: [idle]) { event in
            if case .taskFinished = event { finished.fulfill() }
        }
        launcher.start()
        launcher.reset()
        launcher.start()
        XCTAssertTrue(TestExecutionLog.values.isEmpty)
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertEqual(TestExecutionLog.values, ["idle"])
    }

    func testSourceUpdateDoesNotRetriggerTasks() {
        TestExecutionLog.values = []
        var observedSource: LaunchSource?
        let launcher = Launcher(
            descriptors: [high],
            eventHandler: { event in
                if case .sourceUpdated(let source) = event {
                    observedSource = source
                }
            }
        )

        launcher.start()
        launcher.updateSource(.shortcut("compose"))

        XCTAssertEqual(launcher.source, .shortcut("compose"))
        XCTAssertEqual(observedSource, .shortcut("compose"))
        XCTAssertEqual(TestExecutionLog.values, ["high"])
    }

    func testImageFilterSkipsOnlySharedCacheImages() {
        let cached = UInt32(MH_DYLIB_IN_CACHE)
        let flags = UInt32(MH_DYLDLINK | MH_TWOLEVEL)
        XCTAssertTrue(LaunchTaskSectionReader.shouldScanImage(flags: 0))
        XCTAssertTrue(LaunchTaskSectionReader.shouldScanImage(flags: flags))
        XCTAssertFalse(LaunchTaskSectionReader.shouldScanImage(flags: cached))
        XCTAssertFalse(LaunchTaskSectionReader.shouldScanImage(flags: cached | flags))
    }

    func testMacroTaskIsDiscoveredFromMachOSection() {
        let descriptor = LaunchTaskSectionReader.taskDescriptors().first {
            $0.info.identifier.rawValue == String(reflecting: MacroDiscoveredTask.self)
        }

        XCTAssertEqual(descriptor?.info.phase, .active)
        XCTAssertEqual(descriptor?.info.priority, 7)
        XCTAssertEqual(descriptor?.info.execution, .mainActor)
    }
}
