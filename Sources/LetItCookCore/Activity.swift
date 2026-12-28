import Foundation

/// A process match is a candidate. Only evidence from this evaluation can start or extend grace.
public struct Activity: Sendable {
    public enum Signal: String, Equatable, Sendable {
        case codexTurn = "Active turn"
        case claudeHook = "Claude hook"
        case claudeSession = "Claude session"
        case conversation = "Active step"
        case tool = "Running a tool"
        case cpu = "Sustained CPU"
    }

    public struct Summary: Equatable, Sendable {
        public let signals: [Int32: Signal]
        public let signalNames: [Int32: String]
        public var activeCount: Int { signals.count }

        public init(signals: [Int32: Signal] = [:], signalNames: [Int32: String] = [:]) {
            self.signals = signals
            self.signalNames = signalNames
        }
    }

    public struct Evidence: Sendable {
        public var codexWorking: Set<Int32> = []
        public var claudeHooksEnabled = false
        public var claudeSessions: [Int32: ClaudeSessionState] = [:]
        public var hookBusy: [HookSession] = []
        public var hookExpired: [HookSession] = []
        public var workingConversations: Set<Int32> = []

        public init() {}
    }

    private struct Candidate: Equatable, Sendable {
        let start: Date?
        let name: String
    }

    private var previous: [Int32: Candidate] = [:]
    public init() {}

    public mutating func evaluate(_ report: AgentReport, evidence: Evidence = Evidence()) -> Summary {
        var signals: [Int32: Signal] = [:]
        var signalNames: [Int32: String] = [:]
        var candidates: [Int32: Candidate] = [:]
        let hooks = Set(evidence.hookBusy.map(\.pid).filter { $0 > 1 })
        let expired = Set(evidence.hookExpired.map(\.pid).filter { $0 > 1 })

        for agent in report.agents {
            let members = agent.members
            let pid = agent.pid
            if evidence.codexWorking.contains(where: { members[$0] == "codex" }) {
                signals[pid] = .codexTurn
                if agent.name != "codex" { signalNames[pid] = "codex" }
                continue
            }
            if evidence.claudeHooksEnabled, hooks.contains(where: { members[$0] == "claude" }) {
                signals[pid] = .claudeHook
                if agent.name != "claude" { signalNames[pid] = "claude" }
                continue
            }
            if !evidence.claudeHooksEnabled, evidence.claudeSessions.contains(where: {
                $0.value.isBusy && members[$0.key] == "claude"
            }) {
                signals[pid] = .claudeSession
                if agent.name != "claude" { signalNames[pid] = "claude" }
                continue
            }
            if let member = evidence.workingConversations.filter({
                members[$0] == "agy" || members[$0] == "antigravity"
            }).min(), let name = members[member] {
                signals[pid] = .conversation
                if agent.name != name { signalNames[pid] = name }
                continue
            }

            // Never infer a turn from startup CPU, indexing or a leftover subprocess
            // when the agent has its own explicit run state.
            if AgentMatcher.sessionAgents.contains(agent.name) { continue }
            if agent.name == "claude", evidence.claudeSessions[pid]?.isBusy == false { continue }
            let hooked = agent.name == "claude" && evidence.claudeHooksEnabled
            if hooked && !expired.contains(where: { members[$0] == "claude" }) {
                continue // A stop or permission prompt removed the marker.
            }
            guard report.hasBaseline, agent.isBusy else { continue }
            let signal: Signal
            if agent.isService || hooked {
                // A server indexing a project or a Claude permission prompt is insufficient.
                // A sustained tool can still carry a long build past a hook timeout.
                guard agent.toolFraction >= 0.10 else { continue }
                signal = .tool
            } else {
                signal = agent.toolFraction >= 0.10 ? .tool : .cpu
            }
            let candidate = Candidate(start: agent.start, name: agent.name)
            candidates[pid] = candidate
            // Require two complete, consecutive samples of the same process, never two
            // different processes that happen to have reused the same pid.
            if previous[pid] == candidate { signals[pid] = signal }
        }
        previous = candidates
        return Summary(signals: signals, signalNames: signalNames)
    }
}

/// Monotonic within a monitoring session. Off, changing the monitored processes, or a clock
/// reversal clears history. Grace never starts just because a process was present at launch.
public struct AutoSession: Sendable {
    public private(set) var lastActivity: Date?
    public init() {}

    public mutating func record(_ activity: Activity.Summary, at now: Date, grace: TimeInterval) {
        if activity.activeCount > 0 {
            lastActivity = now
        } else if let last = lastActivity, now < last || now.timeIntervalSince(last) >= grace {
            lastActivity = nil
        }
    }
}
