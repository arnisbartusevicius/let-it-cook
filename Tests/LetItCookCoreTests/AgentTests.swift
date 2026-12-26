import Foundation
import Testing
@testable import LetItCookCore

@Suite struct AgentMatcherTests {
    let matcher = AgentMatcher(names: AgentMatcher.defaultNames)

    @Test func claudeCliWithVersionedBinary() {
        // ~/.local/bin/claude is a symlink to ~/.local/share/claude/versions/<version>.
        #expect(matcher.match(executablePath: "/Users/me/.local/share/claude/versions/2.1.337", argv: ["claude", "--resume"]) == "claude")
    }

    @Test func claudeDesktopSession() {
        let path = "/Users/me/Library/Application Support/Claude/claude-code/a/claude.app/Contents/MacOS/claude"
        #expect(matcher.match(executablePath: path, argv: [path, "--output-format", "stream-json"]) == "claude")
    }

    @Test func claudeDesktopAppItselfIsNotAnAgent() {
        #expect(matcher.match(executablePath: "/Applications/Claude.app/Contents/MacOS/Claude", argv: ["/Applications/Claude.app/Contents/MacOS/Claude"]) == nil)
        let helper = "/Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper"
        #expect(matcher.match(executablePath: helper, argv: [helper, "--type=renderer"]) == nil)
    }

    @Test func antigravityDesktopAndIdeServers() {
        let server = "/Applications/Antigravity.app/Contents/Resources/bin/language_server"
        #expect(matcher.match(
            executablePath: server,
            argv: [server, "--standalone", "--override_ide_name", "antigravity", "--subclient_type", "hub"]
        ) == "antigravity")

        let ideServer = "/Users/me/.gemini/antigravity-ide/bin/language_server_macos_arm"
        #expect(matcher.match(
            executablePath: ideServer,
            argv: [ideServer, "--app_data_dir", "antigravity-ide"]
        ) == "antigravity")

        // Even when launched from an arbitrary path, Antigravity flags identify it.
        #expect(matcher.match(
            executablePath: "/opt/bin/language_server",
            argv: ["/opt/bin/language_server", "--override_ide_name", "antigravity"]
        ) == "antigravity")
    }

    @Test func antigravityElectronAppAndUnrelatedLspAreNotAgents() {
        #expect(matcher.match(
            executablePath: "/Applications/Antigravity.app/Contents/MacOS/Antigravity",
            argv: ["/Applications/Antigravity.app/Contents/MacOS/Antigravity"]
        ) == nil)
        let helper = "/Applications/Antigravity.app/Contents/Frameworks/Antigravity Helper (Renderer).app/Contents/MacOS/Antigravity Helper (Renderer)"
        #expect(matcher.match(executablePath: helper, argv: [helper, "--type=renderer"]) == nil)
        // One-shot metadata query shouldn't stand alone as an agent root.
        let server = "/Applications/Antigravity.app/Contents/Resources/bin/language_server"
        #expect(matcher.match(
            executablePath: server,
            argv: [server, "agentapi", "get-conversation-metadata", "abc"]
        ) == nil)
        // Generic language_server from another tool must not match.
        #expect(matcher.match(
            executablePath: "/usr/local/bin/language_server",
            argv: ["language_server", "--stdio"]
        ) == nil)
        // Opting out of antigravity in settings disables the match.
        let withoutAgy = AgentMatcher(names: ["claude", "codex"])
        #expect(withoutAgy.match(
            executablePath: server,
            argv: [server, "--standalone", "--override_ide_name", "antigravity"]
        ) == nil)
    }

    @Test func antigravityCliAndGeminiCli() {
        #expect(matcher.match(executablePath: "/Users/me/.local/bin/agy", argv: ["agy"]) == "agy")
        #expect(matcher.match(
            executablePath: "/opt/homebrew/bin/node",
            argv: ["node", "/opt/homebrew/lib/node_modules/@google/gemini-cli/dist/index.js"]
        ) == "gemini")
        #expect(matcher.match(executablePath: "/usr/local/bin/gemini-cli", argv: ["gemini-cli"]) == "gemini")
    }

    @Test func nodeScriptAgent() {
        #expect(matcher.match(executablePath: "/opt/homebrew/bin/node", argv: ["node", "/opt/homebrew/bin/codex"]) == "codex")
        #expect(matcher.match(executablePath: "/opt/homebrew/bin/node", argv: ["node", "--no-warnings", "/opt/homebrew/lib/node_modules/@openai/codex/bin/codex.js"]) == "codex")
    }

    @Test func pythonScriptAgent() {
        #expect(matcher.match(executablePath: "/usr/bin/python3.12", argv: ["/usr/bin/python3.12", "/Users/me/.local/bin/aider"]) == "aider")
    }

    @Test func nativeCodexBinary() {
        #expect(matcher.match(executablePath: "/opt/homebrew/lib/node_modules/@openai/codex/vendor/codex", argv: ["codex"]) == "codex")
    }

    @Test func interpreterWithFlagValues() {
        #expect(matcher.match(executablePath: "/opt/homebrew/bin/node", argv: ["node", "-r", "preload.js", "/x/codex.js"]) == "codex")
        #expect(matcher.match(executablePath: "/opt/homebrew/bin/bun", argv: ["bun", "run", "codex"]) == "codex")
    }

    @Test func nonInterpreterArgumentsAreIgnored() {
        // `vim claude` or `less codex.js` must not count.
        #expect(matcher.match(executablePath: "/usr/bin/vim", argv: ["vim", "claude"]) == nil)
        #expect(matcher.match(executablePath: "/usr/bin/less", argv: ["less", "codex.js"]) == nil)
    }

    @Test func caseSensitive() {
        #expect(matcher.match(executablePath: "/bin/Codex", argv: ["Codex"]) == nil)
    }

    @Test func emptyMatcher() {
        #expect(AgentMatcher(names: []).match(executablePath: "/bin/claude", argv: ["claude"]) == nil)
    }

    @Test func parseList() {
        #expect(AgentMatcher.parseList(" claude, codex,,aider\nfoo ") == ["claude", "codex", "aider", "foo"])
    }
}

@Suite struct ActivityTrackerTests {
    let matcher = AgentMatcher(names: ["claude"])
    let t0 = Date(timeIntervalSince1970: 1_000)
    let second: UInt64 = 1_000_000_000

    func p(_ pid: Int32, _ ppid: Int32, _ name: String, cpu: UInt64, children: UInt64 = 0, start: Date? = nil) -> ProcSample {
        ProcSample(pid: pid, ppid: ppid, executablePath: "/bin/\(name)", argv: [name], ownNanos: cpu, childNanos: children, startTime: start)
    }

    @Test func firstScanHasNoBaseline() {
        var tracker = ActivityTracker()
        let r = tracker.update(samples: [p(10, 1, "claude", cpu: 5 * second)], matcher: matcher, now: t0)
        #expect(!r.hasBaseline)
        #expect(r.agents.count == 1)
        #expect(r.agents[0].cpuFraction == nil)
        #expect(r.busyCount == 0)
    }

    @Test func idleAgentIsNotBusy() {
        var tracker = ActivityTracker(busyThreshold: 0.03)
        _ = tracker.update(samples: [p(10, 1, "claude", cpu: 5 * second)], matcher: matcher, now: t0)
        // 10 ms of CPU over 10 s = 0.1%
        let r = tracker.update(samples: [p(10, 1, "claude", cpu: 5 * second + 10_000_000)], matcher: matcher, now: t0 + 10)
        #expect(r.hasBaseline)
        #expect(r.busyCount == 0)
        #expect(abs(r.agents[0].cpuFraction! - 0.001) < 1e-9)
    }

    @Test func busyAgent() {
        var tracker = ActivityTracker(busyThreshold: 0.03)
        _ = tracker.update(samples: [p(10, 1, "claude", cpu: 0)], matcher: matcher, now: t0)
        let r = tracker.update(samples: [p(10, 1, "claude", cpu: second)], matcher: matcher, now: t0 + 10)
        #expect(r.busyCount == 1)
    }

    @Test func childWorkCountsTowardAgent() {
        var tracker = ActivityTracker(busyThreshold: 0.03)
        let before = [p(10, 1, "claude", cpu: 0), p(11, 10, "zsh", cpu: 0), p(12, 11, "swift-build", cpu: 0)]
        _ = tracker.update(samples: before, matcher: matcher, now: t0)
        let after = [p(10, 1, "claude", cpu: 0), p(11, 10, "zsh", cpu: 0), p(12, 11, "swift-build", cpu: 5 * second)]
        let r = tracker.update(samples: after, matcher: matcher, now: t0 + 10)
        #expect(r.agents.map(\.pid) == [10])
        #expect(r.busyCount == 1)
    }

    @Test func newChildSinceLastScanCountsFully() {
        var tracker = ActivityTracker(busyThreshold: 0.03)
        _ = tracker.update(samples: [p(10, 1, "claude", cpu: 0)], matcher: matcher, now: t0)
        let r = tracker.update(samples: [p(10, 1, "claude", cpu: 0), p(20, 10, "cc", cpu: second)], matcher: matcher, now: t0 + 10)
        #expect(r.busyCount == 1)
    }

    @Test func unrelatedProcessesDontCount() {
        var tracker = ActivityTracker(busyThreshold: 0.03)
        _ = tracker.update(samples: [p(10, 1, "claude", cpu: 0), p(30, 1, "chrome", cpu: 0)], matcher: matcher, now: t0)
        let r = tracker.update(samples: [p(10, 1, "claude", cpu: 0), p(30, 1, "chrome", cpu: 50 * second)], matcher: matcher, now: t0 + 10)
        #expect(r.busyCount == 0)
    }

    @Test func nestedAgentsCountOnce() {
        var tracker = ActivityTracker()
        let samples = [p(10, 1, "claude", cpu: 0), p(11, 10, "claude", cpu: 0)]
        let r = tracker.update(samples: samples, matcher: matcher, now: t0)
        #expect(r.agents.map(\.pid) == [10])
    }

    @Test func separateAgentsAreSeparate() {
        var tracker = ActivityTracker()
        let r = tracker.update(samples: [p(10, 1, "claude", cpu: 0), p(20, 1, "claude", cpu: 0)], matcher: matcher, now: t0)
        #expect(r.agents.map(\.pid) == [10, 20])
    }

    @Test func cpuGoingBackwardsIsIgnored() {
        // A reused pid could report less CPU than before; never underflow.
        var tracker = ActivityTracker()
        _ = tracker.update(samples: [p(10, 1, "claude", cpu: 10 * second)], matcher: matcher, now: t0)
        let r = tracker.update(samples: [p(10, 1, "claude", cpu: 0)], matcher: matcher, now: t0 + 10)
        #expect(r.agents[0].cpuFraction == 0)
    }

    @Test func reapedChildIsNotCountedTwice() {
        // A long-lived idle child (say an MCP server with 100 s of CPU) exits and is reaped:
        // the parent's child time jumps by 100 s, but that CPU was used long ago.
        var tracker = ActivityTracker()
        _ = tracker.update(samples: [p(10, 1, "claude", cpu: 0), p(11, 10, "mcp", cpu: 100 * second)], matcher: matcher, now: t0)
        let r = tracker.update(samples: [p(10, 1, "claude", cpu: 0, children: 100 * second + 1_000_000)], matcher: matcher, now: t0 + 10)
        #expect(r.busyCount == 0)
        #expect(abs(r.agents[0].cpuFraction! - 0.0001) < 1e-9) // only the 1 ms used since the last scan
    }

    @Test func shortLivedChildBetweenScansCounts() {
        // A compile step that starts and finishes between scans only shows up as parent child time.
        var tracker = ActivityTracker()
        _ = tracker.update(samples: [p(10, 1, "claude", cpu: 0)], matcher: matcher, now: t0)
        let r = tracker.update(samples: [p(10, 1, "claude", cpu: 0, children: 2 * second)], matcher: matcher, now: t0 + 10)
        #expect(r.busyCount == 1)
    }

    @Test func processMissingFromLastScanButOldIsNotNew() {
        // A process skipped in one scan (unreadable for a moment) must not count its lifetime CPU.
        var tracker = ActivityTracker()
        _ = tracker.update(samples: [p(10, 1, "claude", cpu: 0)], matcher: matcher, now: t0)
        let old = p(11, 10, "node", cpu: 500 * second, start: t0 - 3600)
        let r = tracker.update(samples: [p(10, 1, "claude", cpu: 0), old], matcher: matcher, now: t0 + 10)
        #expect(r.busyCount == 0)
    }

    @Test func processStartedSinceLastScanCountsFully() {
        var tracker = ActivityTracker()
        _ = tracker.update(samples: [p(10, 1, "claude", cpu: 0)], matcher: matcher, now: t0)
        let fresh = p(11, 10, "swiftc", cpu: second, start: t0 + 5)
        let r = tracker.update(samples: [p(10, 1, "claude", cpu: 0), fresh], matcher: matcher, now: t0 + 10)
        #expect(r.busyCount == 1)
    }

    @Test func maintenanceAloneIsBelowDefaultThreshold() {
        // Refresh timers and other housekeeping are too weak to prove work.
        var tracker = ActivityTracker()
        _ = tracker.update(samples: [p(10, 1, "claude", cpu: 0), p(20, 1, "claude", cpu: 0)], matcher: matcher, now: t0)
        let r = tracker.update(
            samples: [p(10, 1, "claude", cpu: 8_000_000), p(20, 1, "claude", cpu: 70_000_000)],
            matcher: matcher, now: t0 + 10
        )
        #expect(r.agents.map(\.isBusy) == [false, false])
    }

    @Test func parentCycleDoesNotHang() {
        var tracker = ActivityTracker()
        let samples = [p(10, 11, "claude", cpu: 0), p(11, 10, "claude", cpu: 0)]
        let r = tracker.update(samples: samples, matcher: matcher, now: t0)
        // Both have an agent ancestor in the cycle; the point is that this returns at all.
        #expect(r.agents.count <= 2)
    }
}
