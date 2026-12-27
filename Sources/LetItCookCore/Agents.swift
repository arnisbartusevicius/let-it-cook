import Foundation

public struct ProcSample: Equatable, Sendable {
    public var pid: Int32
    public var ppid: Int32
    public var executablePath: String
    public var argv: [String]
    /// CPU time the process itself used, in nanoseconds.
    public var ownNanos: UInt64
    /// CPU time of children it has reaped (waited for), in nanoseconds.
    public var childNanos: UInt64
    /// Distinguishes a new process from a missed sample or a reused PID.
    public var startTime: Date?

    public var totalNanos: UInt64 { ownNanos &+ childNanos }

    public init(
        pid: Int32, ppid: Int32, executablePath: String, argv: [String],
        ownNanos: UInt64, childNanos: UInt64 = 0, startTime: Date? = nil
    ) {
        self.pid = pid
        self.ppid = ppid
        self.executablePath = executablePath
        self.argv = argv
        self.ownNanos = ownNanos
        self.childNanos = childNanos
        self.startTime = startTime
    }
}

/// One matched process tree, before deciding whether its activity counts.
public struct AgentActivity: Equatable, Sendable {
    public let pid: Int32
    public let name: String
    public let start: Date?
    public let members: [Int32: String]
    public let isService: Bool
    public let cpuFraction: Double?
    public let toolFraction: Double
    public let isBusy: Bool

    public init(pid: Int32, name: String, start: Date? = nil, members: [Int32: String]? = nil,
                isService: Bool = false, cpuFraction: Double?, toolFraction: Double = 0, isBusy: Bool) {
        self.pid = pid
        self.name = name
        self.start = start
        self.members = members ?? [pid: name]
        self.isService = isService
        self.cpuFraction = cpuFraction
        self.toolFraction = toolFraction
        self.isBusy = isBusy
    }
}

public struct AgentReport: Equatable, Sendable {
    public let agents: [AgentActivity]
    public let hasBaseline: Bool

    public var busyCount: Int { agents.filter(\.isBusy).count }

    public init(agents: [AgentActivity], hasBaseline: Bool) {
        self.agents = agents
        self.hasBaseline = hasBaseline
    }

    public func pids(named name: String) -> Set<Int32> {
        var result: Set<Int32> = []
        for agent in agents {
            for (pid, member) in agent.members where member == name {
                result.insert(pid)
            }
        }
        return result
    }
}

/// Measures CPU deltas. Only retain counters, never command lines or environment data.
public struct ActivityTracker: Sendable {
    private struct Seen: Sendable {
        let own: UInt64
        let child: UInt64
        let ppid: Int32
        let start: Date?
    }

    private var previous: [Int32: Seen] = [:]
    private var previousTime: Date?
    private let busyThreshold: Double

    public init(busyThreshold: Double = 0.08) {
        self.busyThreshold = busyThreshold
    }

    public mutating func update(samples: [ProcSample], matcher: AgentMatcher, now: Date) -> AgentReport {
        let elapsed = previousTime.map { now.timeIntervalSince($0) } ?? 0
        // Never extrapolate a millisecond of setup activity, or CPU accumulated across sleep.
        let hasBaseline = (1...15).contains(elapsed)
        let byPid = Dictionary(samples.map { ($0.pid, $0) }, uniquingKeysWith: { _, last in last })
        defer {
            previous = byPid.mapValues {
                Seen(own: $0.ownNanos, child: $0.childNanos, ppid: $0.ppid, start: $0.startTime)
            }
            previousTime = now
        }

        var children: [Int32: [Int32]] = [:]
        var names: [Int32: String] = [:]
        var services: Set<Int32> = []
        for s in byPid.values {
            children[s.ppid, default: []].append(s.pid)
            if let name = matcher.match(executablePath: s.executablePath, argv: s.argv) {
                names[s.pid] = name
                if matcher.isBackgroundService(executablePath: s.executablePath, argv: s.argv) {
                    services.insert(s.pid)
                }
            }
        }

        func hasAgentAncestor(_ pid: Int32) -> Bool {
            var seen: Set<Int32> = [pid]
            var current = byPid[pid]?.ppid
            while let p = current, p > 1, seen.insert(p).inserted {
                if names[p] != nil { return true }
                current = byPid[p]?.ppid
            }
            return false
        }

        // If a whole subtree disappears between samples, credit its already measured CPU to
        // the first surviving ancestor. Deduct from reaped time only, never from that parent's own work.
        var reaped: [Int32: UInt64] = [:]
        for (pid, old) in previous where byPid[pid] == nil || byPid[pid]?.startTime != old.start {
            var parent = old.ppid
            var seen: Set<Int32> = [pid]
            while parent > 1, seen.insert(parent).inserted, let before = previous[parent] {
                if let live = byPid[parent], live.startTime == before.start {
                    reaped[parent, default: 0] &+= old.own &+ old.child
                    break
                }
                parent = before.ppid
            }
        }

        func delta(_ s: ProcSample) -> UInt64 {
            guard let before = previous[s.pid], before.start == s.startTime else {
                if let start = s.startTime, let last = previousTime, start < last || start > now { return 0 }
                return s.totalNanos
            }
            let own = s.ownNanos - min(s.ownNanos, before.own)
            let child = s.childNanos - min(s.childNanos, before.child)
            return own &+ (child - min(child, reaped[s.pid] ?? 0))
        }

        let intervalNanos = elapsed * 1_000_000_000
        let agents = names.keys.sorted().compactMap { root -> AgentActivity? in
            guard !hasAgentAncestor(root), let name = names[root], let sample = byPid[root] else { return nil }
            var members: [Int32: String] = [:]
            var total = 0.0, tools = 0.0
            var stack = [(root, false, false)]
            var visited: Set<Int32> = []
            while let (pid, inTool, excluded) = stack.popLast() {
                guard visited.insert(pid).inserted, let s = byPid[pid] else { continue }
                if let member = names[pid] { members[pid] = member }
                // A nested session can supply its own evidence. Don't credit its
                // idle background work to the parent CLI's CPU fallback.
                let nestedSession = names[pid].map(AgentMatcher.sessionAgents.contains) ?? false
                let helper = excluded || (pid != root && (nestedSession || Self.isHelper(s)))
                let tool = inTool || (pid != root && Self.isTool(s))
                if hasBaseline && !helper {
                    let usage = Double(delta(s))
                    total += usage
                    if tool { tools += usage }
                }
                for child in children[pid] ?? [] { stack.append((child, tool, helper)) }
            }
            let cpu = hasBaseline ? total / intervalNanos : nil
            let toolCPU = hasBaseline ? tools / intervalNanos : 0
            // Ignore the launch burst and first two refreshes of a new CLI.
            // Explicit work signals and sustained builds need no warm-up.
            let settled = sample.startTime.map { (previousTime ?? now).timeIntervalSince($0) >= 8 } ?? true
            let service = members.contains { $0.value == name && services.contains($0.key) }
            return AgentActivity(pid: root, name: name, start: sample.startTime, members: members,
                                 isService: service, cpuFraction: cpu,
                                 toolFraction: toolCPU,
                                 isBusy: (cpu ?? 0) >= busyThreshold && (settled || toolCPU >= 0.10))
        }
        return AgentReport(agents: agents, hasBaseline: hasBaseline)
    }

    // Long-lived helper servers can index files, poll and run browser renderers while a CLI waits.
    private static func isHelper(_ sample: ProcSample) -> Bool {
        let name = sample.executablePath.split(separator: "/").last ?? ""
        if name.contains(" Helper") || name.hasPrefix("language_server") || name.hasPrefix("mcp-") { return true }
        return sample.argv.prefix(5).contains {
            let item = $0.split(separator: "/").last ?? ""
            return item.hasPrefix("mcp-") || item.hasSuffix("-mcp") || item == "mcp" || item == "mcp-server"
        }
    }

    private static let tools: Set<Substring> = [
        "sh", "bash", "zsh", "fish", "make", "cmake", "ninja", "cargo", "rustc", "clang", "cc",
        "swift", "swift-build", "swift-test", "swiftc", "xcodebuild", "go", "pytest", "gradle"
    ]

    private static func isTool(_ sample: ProcSample) -> Bool {
        tools.contains(sample.executablePath.split(separator: "/").last ?? "")
    }
}
