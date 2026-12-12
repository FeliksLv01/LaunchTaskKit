public protocol MainActorLaunchTask {
    @MainActor func launch() throws
}

public protocol MainActorAsyncLaunchTask {
    @MainActor func launch() async throws
}

public protocol BackgroundLaunchTask: Sendable {
    nonisolated func launch() async throws
}

/// Registers a struct or final class with a zero-argument initializer.
/// The execution case selects the launch() requirement independently of the phase.
@attached(member, names: named(_LaunchRegistration), named(_launchTaskEntry))
@attached(memberAttribute)
@attached(extension, conformances: MainActorLaunchTask, MainActorAsyncLaunchTask, BackgroundLaunchTask)
public macro LaunchTaskEntry(
    id: LaunchTaskID? = nil,
    phase: LaunchPhase,
    execution: LaunchExecution = .mainActor,
    priority: LaunchTaskPriority = .normal,
    dependencies: [LaunchTaskID] = []
) = #externalMacro(module: "LaunchTaskKitMacros", type: "LaunchTaskEntryMacro")

/// Registers a task for the `.bootstrap` phase.
@attached(member, names: named(_LaunchRegistration), named(_launchTaskEntry))
@attached(memberAttribute)
@attached(extension, conformances: MainActorLaunchTask, MainActorAsyncLaunchTask, BackgroundLaunchTask)
public macro BootstrapTask(
    id: LaunchTaskID? = nil,
    execution: LaunchExecution = .mainActor,
    priority: LaunchTaskPriority = .normal,
    dependencies: [LaunchTaskID] = []
) = #externalMacro(module: "LaunchTaskKitMacros", type: "LaunchTaskEntryMacro")

/// Registers a task for the `.launch` phase.
@attached(member, names: named(_LaunchRegistration), named(_launchTaskEntry))
@attached(memberAttribute)
@attached(extension, conformances: MainActorLaunchTask, MainActorAsyncLaunchTask, BackgroundLaunchTask)
public macro LaunchTask(
    id: LaunchTaskID? = nil,
    execution: LaunchExecution = .mainActor,
    priority: LaunchTaskPriority = .normal,
    dependencies: [LaunchTaskID] = []
) = #externalMacro(module: "LaunchTaskKitMacros", type: "LaunchTaskEntryMacro")

/// Registers a task for the `.active` phase.
@attached(member, names: named(_LaunchRegistration), named(_launchTaskEntry))
@attached(memberAttribute)
@attached(extension, conformances: MainActorLaunchTask, MainActorAsyncLaunchTask, BackgroundLaunchTask)
public macro ActiveTask(
    id: LaunchTaskID? = nil,
    execution: LaunchExecution = .mainActor,
    priority: LaunchTaskPriority = .normal,
    dependencies: [LaunchTaskID] = []
) = #externalMacro(module: "LaunchTaskKitMacros", type: "LaunchTaskEntryMacro")

/// Registers a task for the `.idle` phase.
@attached(member, names: named(_LaunchRegistration), named(_launchTaskEntry))
@attached(memberAttribute)
@attached(extension, conformances: MainActorLaunchTask, MainActorAsyncLaunchTask, BackgroundLaunchTask)
public macro IdleTask(
    id: LaunchTaskID? = nil,
    execution: LaunchExecution = .mainActor,
    priority: LaunchTaskPriority = .normal,
    dependencies: [LaunchTaskID] = []
) = #externalMacro(module: "LaunchTaskKitMacros", type: "LaunchTaskEntryMacro")

/// Registers a task for the `.firstFrameIdle` phase.
@attached(member, names: named(_LaunchRegistration), named(_launchTaskEntry))
@attached(memberAttribute)
@attached(extension, conformances: MainActorLaunchTask, MainActorAsyncLaunchTask, BackgroundLaunchTask)
public macro FirstFrameIdleTask(
    id: LaunchTaskID? = nil,
    execution: LaunchExecution = .mainActor,
    priority: LaunchTaskPriority = .normal,
    dependencies: [LaunchTaskID] = []
) = #externalMacro(module: "LaunchTaskKitMacros", type: "LaunchTaskEntryMacro")
