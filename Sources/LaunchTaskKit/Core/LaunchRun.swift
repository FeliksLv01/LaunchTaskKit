import Foundation

/// Owns one start/reset cycle. Callbacks can synchronously reset and restart the launcher.
@MainActor
final class LaunchRun {
    private let startUptime = ProcessInfo.processInfo.systemUptime
    private let registry = LaunchTaskRegistry()
    private let eventHandler: Launcher.EventHandler?
    private var phases: [LaunchPhase] = []
    private var draining = false
    private var preparing = true
    private var idleScheduler: RunLoopIdleScheduler?
    private var asyncTasks: [LaunchTaskID: Task<Void, Never>] = [:]
    private var cancelled = false

    init(eventHandler: Launcher.EventHandler?) {
        self.eventHandler = eventHandler
    }

    func start(_ descriptors: [LaunchTaskDescriptor]) {
        guard !cancelled else { return }
        for event in registry.prepare(descriptors) {
            guard !cancelled else { return }
            eventHandler?(event)
        }
        preparing = false
        trigger(.bootstrap)
        trigger(.launch)
        trigger(.idle)
        drain()
    }

    func trigger(_ phase: LaunchPhase) {
        guard !cancelled, !phases.contains(phase) else { return }
        phases.append(phase)
        drain()
    }

    private func next(idle: Bool) -> LaunchTaskDescriptor? {
        for phase in phases where phase.isIdle == idle {
            if let descriptor = registry.next(phase) { return descriptor }
        }
        return nil
    }

    // Completion can unlock work in an already triggered phase. Avoid recursive
    // scheduling when synchronous tasks complete or callbacks trigger more phases.
    private func drain() {
        guard !preparing, !draining, !cancelled else { return }
        draining = true
        defer { draining = false }
        while !cancelled, let task = next(idle: false) { execute(task) }
        guard !cancelled else { return }
        if phases.contains(where: { $0.isIdle && registry.hasReady($0) }) {
            if idleScheduler == nil {
                idleScheduler = RunLoopIdleScheduler { [weak self] in
                    guard let self, !self.cancelled, let task = self.next(idle: true) else { return }
                    self.execute(task)
                    self.drain()
                }
            }
            idleScheduler?.start()
        } else {
            idleScheduler?.stop()
        }
    }

    func cancel() {
        cancelled = true
        idleScheduler?.stop()
        asyncTasks.values.forEach { $0.cancel() }
    }

    private func execute(_ descriptor: LaunchTaskDescriptor) {
        let info = descriptor.info
        eventHandler?(.taskStarted(info))
        guard !cancelled else { return }
        let timing = TaskTiming(info: info, origin: startUptime)
        switch descriptor.body {
        case .mainActor(let work):
            finish(timing.result(start: timing.dispatch, outcome: Result { try work() }))
        case .mainActorAsync(let work):
            asyncTasks[info.identifier] = Task { @MainActor [weak self] in
                guard !Task.isCancelled else { return }
                let completion = await timing.measure(work)
                self?.finish(completion)
            }
        case .background(let work):
            asyncTasks[info.identifier] = Task.detached { @Sendable [weak self] in
                guard !Task.isCancelled else { return }
                let completion = await timing.measure { try await work() }
                await self?.finish(completion)
            }
        }
    }

    private func finish(_ result: LaunchTaskResult) {
        guard !cancelled else { return }
        asyncTasks[result.task.identifier] = nil
        eventHandler?(.taskFinished(result))
        guard !cancelled else { return }
        for event in registry.complete(result) {
            guard !cancelled else { return }
            eventHandler?(event)
        }
        drain()
    }
}

private extension LaunchPhase {
    var isIdle: Bool { self == .idle || self == .firstFrameIdle }
}

private struct TaskTiming: Sendable {
    let info: LaunchTaskInfo
    let origin: TimeInterval
    let dispatch = ProcessInfo.processInfo.systemUptime

    // Inherit the calling task's executor for both timestamps.
    func measure(
        _ work: @isolated(any) @Sendable () async throws -> Void,
        isolation: isolated (any Actor)? = #isolation
    ) async -> LaunchTaskResult {
        let start = ProcessInfo.processInfo.systemUptime
        do {
            try await work()
            return result(start: start, outcome: .success(()))
        } catch {
            return result(start: start, outcome: .failure(error))
        }
    }

    nonisolated func result(start: TimeInterval, outcome: Result<Void, Error>) -> LaunchTaskResult {
        let end = ProcessInfo.processInfo.systemUptime
        let failure: Error?
        switch outcome {
        case .success: failure = nil
        case .failure(let error): failure = error
        }
        return LaunchTaskResult(
            task: info,
            dispatchOffset: max(0, dispatch - origin),
            duration: max(0, end - start),
            startOffset: max(0, start - origin),
            endOffset: max(0, end - origin),
            succeeded: failure == nil,
            errorType: failure.map { String(reflecting: type(of: $0)) },
            errorDescription: failure?.localizedDescription
        )
    }
}
