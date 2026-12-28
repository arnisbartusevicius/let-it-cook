import Foundation
import LetItCookCore

struct Detection: Sendable {
    var report = AgentReport(agents: [], hasBaseline: false)
    var activity = Activity.Summary()
    var processCount = 0
    var hooksEnabled = false
    var time: Date?
}

struct AgentMonitor: Sendable {
    typealias Scan = @MainActor (AgentMonitor, [String]) async -> (AgentMonitor, Detection)

    static func sample(_ monitor: AgentMonitor, names: [String]) async -> (AgentMonitor, Detection) {
        await Task.detached(priority: .utility) {
            var next = monitor
            let result = next.scan(names: names)
            return (next, result)
        }.value
    }

    private var scanner = ProcessScanner()
    private var tracker = ActivityTracker()
    private var codex = CodexTurns()
    private var steps = AntigravitySteps()
    private var activity = Activity()

    mutating func scan(names: [String], cleanup: Bool = true) -> Detection {
        let start = Date()
        guard !names.isEmpty else {
            self = AgentMonitor()
            return Detection(time: start)
        }
        let matcher = AgentMatcher(names: names)
        let samples = scanner.snapshot(matcher: matcher)
        let report = tracker.update(samples: samples, matcher: matcher, now: start)
        var evidence = Activity.Evidence()
        evidence.codexWorking = codex.workingPIDs(report.pids(named: "codex"), now: Date())
        evidence.workingConversations = steps.workingPIDs(in: report, now: start)

        if matcher.names.contains("claude") {
            Self.checkClaude(report.pids(named: "claude"), samples: samples, start: start,
                             cleanup: cleanup, evidence: &evidence)
        }

        return Detection(report: report, activity: activity.evaluate(report, evidence: evidence),
                         processCount: samples.count, hooksEnabled: evidence.claudeHooksEnabled, time: start)
    }

    private static func checkClaude(_ pids: Set<Int32>, samples: [ProcSample], start: Date,
                                    cleanup: Bool, evidence: inout Activity.Evidence) {
        // Only --scan needs to report hook installation when Claude isn't running.
        guard !pids.isEmpty || !cleanup else { return }
        evidence.claudeHooksEnabled = ClaudeIntegration.isEnabled()
        guard !pids.isEmpty else { return }
        let markers = evidence.claudeHooksEnabled ? ClaudeIntegration.readSessions(cleanup: cleanup) : []
        if evidence.claudeHooksEnabled && markers.isEmpty { return }
        let relevant = pids.union(markers.map(\.pid))
        var starts: [Int32: Date] = [:]
        for sample in samples where relevant.contains(sample.pid) { starts[sample.pid] = sample.startTime }
        let live = ClaudeIntegration.liveSessions(pids: pids, starts: starts, now: Date())
        if !evidence.claudeHooksEnabled {
            evidence.claudeSessions = live
            return
        }
        let sessions = HookSessions.classify(markers, now: Date(), scanStarted: start, live: live) { pid in
            starts[pid] ?? ((kill(pid, 0) == 0 || errno == EPERM) ? .distantPast : nil)
        }
        if cleanup { ClaudeIntegration.delete(sessions.stale) }
        evidence.hookBusy = sessions.busy
        evidence.hookExpired = sessions.expired
    }

    @MainActor
    static func printScan() {
        let id = "app.letitcook.mac"
        let defaults = Bundle.main.bundleIdentifier == id ? UserDefaults.standard : (UserDefaults(suiteName: id) ?? .standard)
        let names = AgentMatcher.parseList(Controller.namesText(in: defaults))
        var monitor = AgentMonitor()
        var scan = monitor.scan(names: names, cleanup: false)
        for _ in 0..<2 {
            Thread.sleep(forTimeInterval: Controller.tickInterval)
            scan = monitor.scan(names: names, cleanup: false)
        }
        print("Scanned \(scan.processCount) processes · \(scan.activity.activeCount) working · Claude hooks \(scan.hooksEnabled ? "on" : "off")")
        for agent in scan.report.agents {
            let cpu = agent.cpuFraction.map { String(format: "%.2f%%", $0 * 100) } ?? "—"
            let kind = agent.isService ? "service" : "CLI"
            let state = scan.activity.signals[agent.pid]?.rawValue ?? "no confirmed work"
            let source = scan.activity.signalNames[agent.pid].map { " (\($0))" } ?? ""
            print("pid \(agent.pid)\t\(agent.name) \(kind)\t\(cpu) CPU\t\(state)\(source)")
        }
        if scan.report.agents.isEmpty { print("No matching processes.") }
    }
}
