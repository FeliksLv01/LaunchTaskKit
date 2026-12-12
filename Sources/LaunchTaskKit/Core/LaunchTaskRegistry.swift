/// Per-run dependency graph. Edges point from a prerequisite to its dependents.
@MainActor
final class LaunchTaskRegistry {
    private struct Node {
        let descriptor: LaunchTaskDescriptor
        var remaining: Int
        var dependents: [Int] = []
        var skipped: LaunchTaskSkipReason?
    }

    private var nodes: [Node] = []
    private var indices: [LaunchTaskID: Int] = [:]
    private var ready: [LaunchPhase: [Int]] = [:]
    private var dirty: Set<LaunchPhase> = []

    func prepare(_ descriptors: [LaunchTaskDescriptor]) -> [LaunchTaskEvent] {
        var events: [LaunchTaskEvent] = []
        for descriptor in descriptors {
            let info = descriptor.info
            guard indices[info.identifier] == nil else {
                events.append(.duplicateTaskIgnored(info.identifier))
                continue
            }
            indices[info.identifier] = nodes.count
            nodes.append(Node(descriptor: descriptor, remaining: info.dependencies.count))
        }
        for index in nodes.indices {
            let info = nodes[index].descriptor.info
            for dependency in info.dependencies {
                if let parent = indices[dependency] {
                    nodes[parent].dependents.append(index)
                } else {
                    nodes[index].skipped = .missingDependency(dependency)
                }
            }
            if nodes[index].remaining == 0 { enqueue(index) }
        }
        markCycles()
        let invalid = nodes.indices.filter { nodes[$0].skipped != nil }
        for index in invalid {
            if let reason = nodes[index].skipped {
                events.append(.taskSkipped(nodes[index].descriptor.info, reason))
            }
        }
        events += skipDependents(of: invalid)
        return events
    }

    private func markCycles() {
        var visited = Set<Int>()
        var path: [Int] = []
        var active: [Int: Int] = [:]
        func visit(_ index: Int) {
            if let start = active[index] {
                let cycle = path[start...]
                let ids = cycle.map { nodes[$0].descriptor.info.identifier }
                for member in cycle { nodes[member].skipped = .cycle(ids) }
                return
            }
            guard visited.insert(index).inserted else { return }
            active[index] = path.count
            path.append(index)
            for id in nodes[index].descriptor.info.dependencies {
                if let parent = indices[id] { visit(parent) }
            }
            path.removeLast()
            active[index] = nil
        }
        for index in nodes.indices where nodes[index].remaining > 0 { visit(index) }
    }

    func complete(_ result: LaunchTaskResult) -> [LaunchTaskEvent] {
        guard let index = indices[result.task.identifier] else { return [] }
        guard result.succeeded else { return skipDependents(of: [index]) }
        for child in nodes[index].dependents where nodes[child].skipped == nil {
            nodes[child].remaining -= 1
            if nodes[child].remaining == 0 { enqueue(child) }
        }
        return []
    }

    private func skipDependents(of failed: [Int]) -> [LaunchTaskEvent] {
        var pending = failed
        var events: [LaunchTaskEvent] = []
        while let parent = pending.popLast() {
            let reason = LaunchTaskSkipReason.dependencyFailed(nodes[parent].descriptor.info.identifier)
            for child in nodes[parent].dependents where nodes[child].skipped == nil {
                nodes[child].skipped = reason
                events.append(.taskSkipped(nodes[child].descriptor.info, reason))
                pending.append(child)
            }
        }
        return events
    }

    private func enqueue(_ index: Int) {
        let phase = nodes[index].descriptor.info.phase
        ready[phase, default: []].append(index)
        dirty.insert(phase)
    }

    func hasReady(_ phase: LaunchPhase) -> Bool {
        ready[phase]?.isEmpty == false
    }

    func next(_ phase: LaunchPhase) -> LaunchTaskDescriptor? {
        if dirty.remove(phase) != nil {
            // Pop from the end. Registration index breaks ties even across different ready times.
            ready[phase]?.sort { lhs, rhs in
                let a = nodes[lhs].descriptor.info.priority
                let b = nodes[rhs].descriptor.info.priority
                return a == b ? lhs > rhs : a < b
            }
        }
        guard let index = ready[phase]?.popLast() else { return nil }
        return nodes[index].descriptor
    }
}
