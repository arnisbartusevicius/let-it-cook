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

    @Test func quietClaudeWorksWithoutHooksAndIdleBeatsCPU() {
        var detector = Activity()
        var e = Activity.Evidence()
        e.claudeSessions[10] = ClaudeSessionState(id: "a", isBusy: true, updated: now - 900)
        #expect(detector.evaluate(report(cpu: 0), evidence: e).signals == [10: .claudeSession])
        e.claudeSessions[10] = ClaudeSessionState(id: "a", isBusy: false, updated: now)
        for _ in 0..<3 {
            #expect(detector.evaluate(report(cpu: 2, tool: 1), evidence: e).signals.isEmpty)
        }
        e.claudeSessions = [:]
        #expect(detector.evaluate(report(), evidence: e).signals.isEmpty)
        #expect(detector.evaluate(report(), evidence: e).signals == [10: .cpu])
    }

    @Test func nestedClaudeStatusNeedsItsOwnPIDAndCannotOverrideStop() {
        var detector = Activity()
        var e = Activity.Evidence()
        let nested = report("codex", cpu: 0, nested: "claude")
        let busy = ClaudeSessionState(id: "a", isBusy: true, updated: now)
        e.claudeSessions = [10: busy, 20: busy]
        #expect(detector.evaluate(nested, evidence: e).signals.isEmpty)
        e.claudeSessions = [11: busy]
        let active = detector.evaluate(nested, evidence: e)
        #expect(active.signals == [10: .claudeSession])
        #expect(active.signalNames == [10: "claude"])
        e.claudeHooksEnabled = true
        e.hookBusy = [.init(id: "a", pid: 11, updated: now)]
        #expect(detector.evaluate(nested, evidence: e).signals == [10: .claudeHook])
        e.hookBusy = []
        #expect(detector.evaluate(nested, evidence: e).signals.isEmpty)
    }

    @Test func serverNeedsMoreThanIndexing() {
        var detector = Activity()
        let server = report("antigravity", service: true)
        for _ in 0..<3 { #expect(detector.evaluate(server).activeCount == 0) }
        var e = Activity.Evidence()
        e.workingConversations = [10]
        #expect(detector.evaluate(server, evidence: e).signals == [10: .conversation])
        let build = report("antigravity", service: true, tool: 0.3)
        #expect(detector.evaluate(build).activeCount == 0)
        #expect(detector.evaluate(build).signals.isEmpty)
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
        #expect(detector.evaluate(report(tool: 0.4), evidence: e).signals.isEmpty)
        e.hookExpired = [.init(id: "a", pid: 10, updated: now - 120)]
        #expect(detector.evaluate(report(tool: 0.4), evidence: e).signals.isEmpty)
        #expect(detector.evaluate(report(tool: 0.4), evidence: e).signals == [10: .tool])
        e.hookExpired = []
        #expect(detector.evaluate(report(tool: 0.4), evidence: e).signals.isEmpty)
    }
}


extension ActivityTests {
    @Test(arguments: ["agy", "antigravity", "codex"])
    func launchAndBackgroundToolsCannotStartGrace(_ name: String) {
        var detector = Activity()
        var session = AutoSession()
        for i in 0..<6 {
            let sample = report(name, cpu: 2, tool: 1)
            let activity = detector.evaluate(sample)
            session.record(activity, at: now + Double(i * 4), grace: 120)
            #expect(activity.signals.isEmpty)
            #expect(session.lastActivity == nil)
        }
    }

    @Test func conversationBelongsToItsWriterEvenWhenNested() {
        var detector = Activity()
        let idle = report("agy").agents[0]
        let parent = AgentActivity(pid: 20, name: "codex", members: [20: "codex", 21: "agy"],
                                   isService: true, cpuFraction: 0, isBusy: false)
        let sample = AgentReport(agents: [idle, parent], hasBaseline: true)
        var evidence = Activity.Evidence()
        evidence.workingConversations = [21, 999]
        let result = detector.evaluate(sample, evidence: evidence)
        #expect(result.signals == [20: .conversation])
        #expect(result.signalNames == [20: "agy"])
        evidence.workingConversations = [20]
        #expect(detector.evaluate(sample, evidence: evidence).signals.isEmpty)
    }
}

extension ActivityTrackerTests {
    @Test func startupCPUAndSteadyRedrawsDoNotProveWork() {
        var tracker = ActivityTracker()
        var detector = Activity()
        for (i, millis) in [0, 2400, 4000, 4160, 4320, 4480].enumerated() {
            let sample = p(12, 1, "claude", cpu: UInt64(millis) * 1_000_000, start: t0)
            let r = tracker.update(samples: [sample], matcher: matcher, now: t0 + Double(i * 4))
            #expect(detector.evaluate(r).signals.isEmpty)
        }
    }

    @Test func sustainedBuildDuringStartupCounts() {
        var tracker = ActivityTracker()
        var detector = Activity()
        for i in 0...2 {
            let samples = [p(12, 1, "claude", cpu: 0, start: t0),
                           p(13, 12, "swift-build", cpu: UInt64(i) * second, start: t0)]
            let r = tracker.update(samples: samples, matcher: matcher, now: t0 + Double(i * 4))
            let active = detector.evaluate(r)
            #expect(active.signals[12] == (i == 2 ? .tool : nil))
        }
    }

    @Test func idleNestedAgentCannotTriggerFallbackInItsParent() {
        var tracker = ActivityTracker()
        let enabled = AgentMatcher(names: ["claude", "agy"])
        for i in 0...3 {
            let samples = [p(1_000, 1, "claude", cpu: 0), p(1_001, 1_000, "agy", cpu: UInt64(i) * second),
                           p(1_002, 1_001, "zsh", cpu: UInt64(i) * second)]
            let report = tracker.update(samples: samples, matcher: enabled, now: t0 + Double(i * 4))
            #expect(report.pids(named: "agy") == [1_001])
            #expect(report.busyCount == 0)
        }
    }
}
