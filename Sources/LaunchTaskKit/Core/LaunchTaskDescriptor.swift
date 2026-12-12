// Public because the macro expands in the consumer's module.
@_documentation(visibility: internal)
public protocol _LaunchTaskRegistration {
    @MainActor static var descriptor: LaunchTaskDescriptor { get }
}

@_documentation(visibility: internal)
public enum LaunchTaskBody: Sendable {
    case mainActor(@MainActor @Sendable () throws -> Void)
    case mainActorAsync(@MainActor @Sendable () async throws -> Void)
    case background(@Sendable () async throws -> Void)
}

@_documentation(visibility: internal)
public struct LaunchTaskDescriptor: Sendable {
    let info: LaunchTaskInfo
    let body: LaunchTaskBody

    public init(
        type: Any.Type,
        id: LaunchTaskID? = nil,
        phase: LaunchPhase,
        priority: LaunchTaskPriority = .normal,
        dependencies: [LaunchTaskID] = [],
        body: LaunchTaskBody
    ) {
        let kind: LaunchExecution
        switch body {
        case .mainActor: kind = .mainActor
        case .mainActorAsync: kind = .mainActorAsync
        case .background: kind = .background
        }
        var seen = Set<LaunchTaskID>()
        self.info = LaunchTaskInfo(
            identifier: id ?? LaunchTaskID(rawValue: String(reflecting: type)),
            phase: phase,
            priority: priority,
            dependencies: dependencies.filter { seen.insert($0).inserted },
            execution: kind
        )
        self.body = body
    }
}
