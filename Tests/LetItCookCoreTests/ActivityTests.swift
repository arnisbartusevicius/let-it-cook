import Foundation
import Testing
@testable import LetItCookCore

@Suite struct ActivityTests {
    let now = Date(timeIntervalSince1970: 1_000)
    func report(_ name: String = "claude", service: Bool = false, cpu: Double = 0.3,
                tool: Double = 0, start: Date? = nil, nested: String? = nil) -> AgentReport {
        var members: [Int32: String] = [10: name]
        members[11] = nested
        return AgentReport(agents: [
            AgentActivity(pid: 10, name: name, start: start, members: members, isService: service,
                          cpuFraction: cpu, toolFraction: tool, isBusy: cpu >= 0.02)
        ], hasBaseline: true)
    }

    @Test func noStartupGraceOrSingleSpike() {
        var detector = Activity()
        var session = AutoSession()
        for sample in [report(cpu: 0), report(cpu: 1), report(cpu: 0)] {
            let activity = detector.evaluate(sample)
            session.record(activity, at: now, grace: 120)
            #expect(activity.activeCount == 0)
            #expect(session.lastActivity == nil)
        }
    }

    @Test func repeatedActivityRequiresStableIdentity() {
        var detector = Activity()
        #expect(detector.evaluate(report(start: now - 60)).activeCount == 0)
        #expect(detector.evaluate(report(start: now)).activeCount == 0)
        #expect(detector.evaluate(report(start: now)).signals == [10: .cpu])
        #expect(detector.evaluate(report(cpu: 0, start: now)).activeCount == 0)
        #expect(detector.evaluate(report(start: now)).activeCount == 0)
    }

    @Test func desktopCodexRequiresTurnEvenWithBusyChildren() {
        var detector = Activity()
        let server = report("codex", service: true, cpu: 4, tool: 3)
        for _ in 0..<4 { #expect(detector.evaluate(server).activeCount == 0) }
        var e = Activity.Evidence()
        e.codexWorking = [10]
        #expect(detector.evaluate(report("codex", service: true, cpu: 0), evidence: e).signals == [10: .codexTurn])
        e.codexWorking = []
        e.codexObserved = [10]
        for _ in 0..<3 {
            #expect(detector.evaluate(report("codex"), evidence: e).activeCount == 0)
        }
    }

    @Test func onlyLiveMatchedClaudeCanUseHooks() {
        var detector = Activity()
        var e = Activity.Evidence()
        e.claudeHooksEnabled = true
        for pid: Int32 in [0, 1, 23, 11] {
            e.hookBusy = [.init(id: "a", pid: pid, updated: now)]
            #expect(detector.evaluate(report(nested: "codex"), evidence: e).activeCount == 0)
        }
        let hook = HookSession(id: "b", pid: 11, updated: now)
        e.hookBusy = [hook, hook, .init(id: "a", pid: 10, updated: now)]
        #expect(detector.evaluate(report(cpu: 0, nested: "claude"), evidence: e).signals == [10: .claudeHook])
        e.claudeHooksEnabled = false
        #expect(detector.evaluate(report(cpu: 0), evidence: e).activeCount == 0)
    }

    @Test func serverNeedsMoreThanIndexing() {
        var detector = Activity()
        let server = report("antigravity", service: true)
        for _ in 0..<3 { #expect(detector.evaluate(server).activeCount == 0) }
        var e = Activity.Evidence()
        e.conversationChanges = ["antigravity"]
        #expect(detector.evaluate(server, evidence: e).signals == [10: .conversation])
        let build = report("antigravity", service: true, tool: 0.3)
        #expect(detector.evaluate(build).activeCount == 0)
        #expect(detector.evaluate(build).signals == [10: .tool])
    }

    @Test func noRevivalAfterGraceOrClockJump() {
        var session = AutoSession()
        session.record(.init(signals: [10: .cpu]), at: now, grace: 60)
        session.record(.init(), at: now + 59, grace: 60)
        #expect(session.lastActivity == now)
        session.record(.init(), at: now + 60, grace: 60)
        session.record(.init(), at: now + 65, grace: 300)
        #expect(session.lastActivity == nil)
        session.record(.init(signals: [10: .cpu]), at: now, grace: 60)
        session.record(.init(), at: now - 60, grace: 60)
        #expect(session.lastActivity == nil)
    }
}

extension ActivityTrackerTests {
    @Test func avoidShortAndStaleIntervals() {
        for gap in [0.2, 0, -5, 120] {
            var tracker = ActivityTracker()
            _ = tracker.update(samples: [p(10, 1, "claude", cpu: 0)], matcher: matcher, now: t0)
            let r = tracker.update(samples: [p(10, 1, "claude", cpu: second)], matcher: matcher, now: t0 + gap)
            #expect(!r.hasBaseline && r.busyCount == 0)
        }
    }

    @Test func reapWholeTreeAndExcludeMCP() {
        var tracker = ActivityTracker()
        let samples = [p(10, 1, "claude", cpu: 0), p(11, 10, "mcp-server", cpu: second), p(12, 11, "node", cpu: 2 * second)]
        _ = tracker.update(samples: samples, matcher: matcher, now: t0)
        let active = samples.prefix(2) + [p(12, 11, "node", cpu: 5 * second)]
        #expect(tracker.update(samples: Array(active), matcher: matcher, now: t0 + 5).busyCount == 0)
        let after = [p(10, 1, "claude", cpu: 0, children: 6 * second)]
        #expect(tracker.update(samples: after, matcher: matcher, now: t0 + 10).busyCount == 0)
    }
}

@Suite struct ConversationTests {
    @Test func growthWhileLiveOnly() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = base.appendingPathComponent("antigravity/conversations")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let file = dir.appendingPathComponent("1.db")
        try Data([0]).write(to: file)
        var tracker = ConversationChanges(base: base)
        let names: Set<String> = ["antigravity"]
        #expect(tracker.update(names: names).isEmpty)
        try Data([1]).write(to: file)
        #expect(tracker.update(names: names).isEmpty)
        try Data([1, 2]).write(to: file)
        #expect(tracker.update(names: names) == names)
        #expect(tracker.update(names: names).isEmpty)
        #expect(tracker.update(names: []).isEmpty)
        try Data([1, 2, 3]).write(to: file)
        #expect(tracker.update(names: names).isEmpty)
    }
}

extension ActivityTests {
    @Test func cliLoadCanShiftFromProcessToTool() {
        var detector = Activity()
        #expect(detector.evaluate(report()).activeCount == 0)
        #expect(detector.evaluate(report(tool: 0.3)).signals == [10: .tool])
        #expect(detector.evaluate(report()).signals == [10: .cpu])
    }

    @Test func longBuildCanOutlastHookLease() {
        var detector = Activity()
        var e = Activity.Evidence()
        e.claudeHooksEnabled = true
        for _ in 0..<3 { #expect(detector.evaluate(report(), evidence: e).activeCount == 0) }
        #expect(detector.evaluate(report(tool: 0.4), evidence: e).activeCount == 0)
        #expect(detector.evaluate(report(tool: 0.4), evidence: e).signals == [10: .tool])
    }
}

extension ConversationTests {
    @Test func sqliteCheckpointIsNotConversationWork() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = base.appendingPathComponent("antigravity-cli/conversations")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let db = dir.appendingPathComponent("1.db")
        let wal = dir.appendingPathComponent("1.db-wal")
        try Data([0]).write(to: db)
        try Data([0]).write(to: wal)
        var tracker = ConversationChanges(base: base)
        #expect(tracker.update(names: ["agy"]).isEmpty)
        try Data([0, 1]).write(to: wal)
        #expect(tracker.update(names: ["agy"]) == ["agy"])
        try Data([0, 1]).write(to: db)
        try FileManager.default.removeItem(at: wal)
        #expect(tracker.update(names: ["agy"]).isEmpty)
    }
}
