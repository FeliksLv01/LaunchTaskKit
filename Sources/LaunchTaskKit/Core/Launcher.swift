import Foundation

/// Discovers, orders, and executes registered launch tasks.
@MainActor
public final class Launcher {
    /// A main-actor callback that receives task and launch-source events.
    public typealias EventHandler = @MainActor (LaunchTaskEvent) -> Void

    /// The latest launch source supplied by the host application.
    public private(set) var source: LaunchSource = .unknown

    private let eventHandler: EventHandler?
    private let discover: @MainActor () -> [LaunchTaskDescriptor]
    private var run: LaunchRun?

    /// Creates an independent launcher.
    public init(eventHandler: EventHandler? = nil) {
        self.eventHandler = eventHandler
        self.discover = LaunchTaskSectionReader.taskDescriptors
    }

    init(descriptors: [LaunchTaskDescriptor], eventHandler: EventHandler? = nil) {
        self.eventHandler = eventHandler
        self.discover = { descriptors }
    }

    /// Discovers registered tasks and begins the bootstrap, launch, and idle phases.
    public func start() {
        guard run == nil else { return }
        let run = LaunchRun(eventHandler: eventHandler)
        self.run = run
        run.start(discover())
    }

    /// Supplies or refines the launch source without restarting any task phase.
    public func updateSource(_ source: LaunchSource) {
        self.source = source
        eventHandler?(.sourceUpdated(source))
    }

    /// Triggers a phase once. Idle phases execute one task per main-run-loop idle turn.
    ///
    /// - Parameter phase: The lifecycle phase to trigger.
    public func trigger(_ phase: LaunchPhase) {
        run?.trigger(phase)
    }

    /// Cancels tracked work. Late completions from this run are discarded.
    public func reset() {
        let previous = run
        run = nil
        source = .unknown
        previous?.cancel()
    }
}
