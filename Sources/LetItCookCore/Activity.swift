import Foundation

/// A process match is a candidate. Only evidence from this evaluation can start or extend grace.
public struct Activity: Sendable {
    public enum Signal: String, Equatable, Sendable {
        case codexTurn = "Active turn"
        case claudeHook = "Claude hook"
        case conversation = "Conversation updated"
        case tool = "Running a tool"
        case cpu = "Sustained CPU"
    }

    public struct Summary: Equatable, Sendable {
        public let signals: [Int32: Signal]
        public var activeCount: Int { signals.count }

        public init(signals: [Int32: Signal] = [:]) { self.signals = signals }
    }

    public struct Evidence: Sendable {
        public var codexWorking: Set<Int32> = []
        public var codexObserved: Set<Int32> = []
        public var claudeHooksEnabled = false
        public var hookBusy: [HookSession] = []
        public var conversationChanges: Set<String> = []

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
        var candidates: [Int32: Candidate] = [:]
        var conversations = evidence.conversationChanges
        let hooks = Set(evidence.hookBusy.map(\.pid).filter { $0 > 1 })

        for agent in report.agents {
            let members = agent.members
            let pid = agent.pid
            if evidence.codexWorking.contains(where: { members[$0] == "codex" }) {
                signals[pid] = .codexTurn
                continue
            }
            if evidence.claudeHooksEnabled, hooks.contains(where: { members[$0] == "claude" }) {
                signals[pid] = .claudeHook
                continue
            }
            if conversations.remove(agent.name) != nil {
                signals[pid] = .conversation
                continue
            }

            // Codex desktop workers host many tools unrelated to a turn. A stopped turn, even
            // with a busy renderer or development server left behind, is definitive.
            if agent.name == "codex", agent.isService || evidence.codexObserved.contains(where: { members[$0] == "codex" }) {
                continue
            }
            guard report.hasBaseline, agent.isBusy else { continue }
            let signal: Signal
            if agent.isService || (agent.name == "claude" && evidence.claudeHooksEnabled) {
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
        return Summary(signals: signals)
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
