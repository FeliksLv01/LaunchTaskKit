import XCTest
@testable import LaunchTaskKit

@MainActor
final class DependencyTests: XCTestCase {
    private func task(
        _ id: LaunchTaskID,
        phase: LaunchPhase = .launch,
        priority: LaunchTaskPriority = .normal,
        after dependencies: [LaunchTaskID] = [],
        body: LaunchTaskBody = .mainActor({})
    ) -> LaunchTaskDescriptor {
        LaunchTaskDescriptor(type: Self.self, id: id, phase: phase, priority: priority,
                             dependencies: dependencies, body: body)
    }

    func testBootstrapPrecedesLaunchAndActiveRequiresHostTrigger() {
        var started: [LaunchTaskID] = []
        let launcher = Launcher(descriptors: [
            task("launch", phase: .launch, priority: .high),
            task("active", phase: .active),
            task("bootstrap", phase: .bootstrap, priority: .low),
        ]) { event in
            if case .taskStarted(let info) = event { started.append(info.identifier) }
        }
        launcher.start()
        XCTAssertEqual(started, ["bootstrap", "launch"])
        launcher.trigger(.active)
        launcher.trigger(.active)
        XCTAssertEqual(started, ["bootstrap", "launch", "active"])
    }

    func testReadyTasksReevaluatePriorityAndBreakTiesByRegistration() {
        var duplicates: [LaunchTaskID] = []
        var started: [LaunchTaskID] = []
        let launcher = Launcher(descriptors: [
            task("dependent", priority: .high, after: ["root", "root"]),
            task("root", priority: 150),
            task("peer", priority: .high),
            task("last", priority: .low),
            task("dependent", priority: 999),
        ]) { event in
            switch event {
            case .taskStarted(let info): started.append(info.identifier)
            case .duplicateTaskIgnored(let id): duplicates.append(id)
            default: break
            }
        }
        launcher.start()
        XCTAssertEqual(duplicates, ["dependent"])
        XCTAssertEqual(started, ["root", "dependent", "peer", "last"])
    }

    func testAsyncJoinDoesNotBlockUnrelatedWorkAndRequiresPhase() async {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let done = expectation(description: "both prerequisites satisfied")
        var started: [LaunchTaskID] = []
        let launcher = Launcher(descriptors: [
            task("join", phase: .bootstrap, after: ["background", "later"]),
            task("background", body: .background { for await _ in stream {} }),
            task("unrelated"),
            task("later", phase: .active),
            task("afterJoin", phase: .active, after: ["join"]),
        ]) { event in
            if case .taskStarted(let info) = event {
                started.append(info.identifier)
                if info.identifier == "afterJoin" { done.fulfill() }
            }
        }
        launcher.start()
        XCTAssertEqual(started, ["background", "unrelated"])
        launcher.trigger(.active)
        launcher.trigger(.active)
        XCTAssertEqual(started, ["background", "unrelated", "later"])
        continuation.finish()
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(started, ["background", "unrelated", "later", "join", "afterJoin"])
        launcher.reset()
    }

    func testMissingDependenciesAndCyclesSkipOnlyAffectedBranchesBeforeDispatch() {
        var skipped: [LaunchTaskID: LaunchTaskSkipReason] = [:]
        var started: [LaunchTaskID] = []
        let launcher = Launcher(descriptors: [
            task("a", after: ["b"]), task("b", after: ["a"]),
            task("child", after: ["a"]), task("self", after: ["self"]),
            task("broken", after: ["missing"]), task("ok"),
        ]) { event in
            switch event {
            case .taskSkipped(let info, let reason):
                XCTAssertTrue(started.isEmpty)
                skipped[info.identifier] = reason
            case .taskStarted(let info): started.append(info.identifier)
            default: break
            }
        }
        launcher.start()
        XCTAssertEqual(started, ["ok"])
        XCTAssertEqual(skipped, [
            "a": .cycle(["a", "b"]), "b": .cycle(["a", "b"]),
            "child": .dependencyFailed("a"), "self": .cycle(["self"]),
            "broken": .missingDependency("missing"),
        ])
    }

    func testMainActorAsyncFailureSkipsTransitiveDependentsOnce() async {
        enum Failure: Error { case expected }
        let done = expectation(description: "skipped descendants")
        done.expectedFulfillmentCount = 2
        var skipped: [LaunchTaskID: LaunchTaskSkipReason] = [:]
        let launcher = Launcher(descriptors: [
            task("root", body: .mainActorAsync {
                await Task.yield()
                throw Failure.expected
            }),
            task("child", after: ["root"]),
            task("grandchild", after: ["child", "root"]),
        ]) { event in
            switch event {
            case .taskStarted(let info): XCTAssertEqual(info.identifier, "root")
            case .taskSkipped(let info, let reason):
                skipped[info.identifier] = reason
                done.fulfill()
            default: break
            }
        }
        launcher.start()
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(skipped, ["child": .dependencyFailed("root"), "grandchild": .dependencyFailed("root")])
        launcher.reset()
    }
}
