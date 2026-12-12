import Foundation

/// The execution model of a registered launch task.
public enum LaunchExecution: Equatable, Sendable {
    /// A main-actor synchronous task.
    case mainActor
    /// An asynchronous task isolated to the main actor.
    case mainActorAsync
    /// A detached asynchronous task.
    case background
}

/// Stable metadata describing a registered launch task.
public struct LaunchTaskInfo: Sendable {
    /// The task identifier.
    public let identifier: LaunchTaskID
    /// The phase that triggers the task.
    public let phase: LaunchPhase
    /// The ordering priority within the phase.
    public let priority: LaunchTaskPriority
    /// Tasks that must succeed before dispatch.
    public let dependencies: [LaunchTaskID]
    /// The task execution model.
    public let execution: LaunchExecution
}

/// The completion result of a launch task.
public struct LaunchTaskResult: Sendable {
    /// Metadata for the completed task.
    public let task: LaunchTaskInfo
    /// Time from start() to dispatch, including waits for phases and dependencies.
    public let dispatchOffset: TimeInterval
    /// Delay between dispatch and actual execution.
    public var queueDuration: TimeInterval { max(0, startOffset - dispatchOffset) }
    /// The elapsed task duration in seconds.
    public let duration: TimeInterval
    /// The task start offset from `Launcher.start()` in seconds.
    public let startOffset: TimeInterval
    /// The task end offset from `Launcher.start()` in seconds.
    public let endOffset: TimeInterval
    /// Whether the task completed without throwing an error.
    public let succeeded: Bool
    /// The dynamic error type when execution failed.
    public let errorType: String?
    /// The localized error description when execution failed.
    public let errorDescription: String?
}

/// Why a task cannot run during this launch.
public enum LaunchTaskSkipReason: Equatable, Sendable {
    case missingDependency(LaunchTaskID)
    case cycle([LaunchTaskID])
    case dependencyFailed(LaunchTaskID)
}

/// An observable event emitted by a launcher.
public enum LaunchTaskEvent: Sendable {
    /// The launcher is about to invoke a synchronous task or submit an asynchronous task.
    case taskStarted(LaunchTaskInfo)
    /// A task finished execution.
    case taskFinished(LaunchTaskResult)
    /// The host supplied or refined the launch source.
    case sourceUpdated(LaunchSource)
    /// A duplicate task identifier was ignored during registration.
    case duplicateTaskIgnored(LaunchTaskID)
    /// An invalid dependency or failed prerequisite prevented execution.
    case taskSkipped(LaunchTaskInfo, LaunchTaskSkipReason)
}
