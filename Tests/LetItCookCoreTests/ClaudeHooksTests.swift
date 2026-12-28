import Darwin
import Foundation
import Testing
@testable import LetItCookCore

@Suite struct JSONValueTests {
    @Test func roundTripKeepsOrderAndNumbersExactly() throws {
        let text = """
        {
          "zeta": 0.1,
          "alpha": [1, -2.50, 3e-5, 1E+2, 12345678901234567890],
          "nested": {"b": true, "a": null},
          "empty": {},
          "list": []
        }
        """
        let value = try JSONValue.parse(text)
        let out = value.formatted()
        #expect(out == """
        {
          "zeta": 0.1,
          "alpha": [
            1,
            -2.50,
            3e-5,
            1E+2,
            12345678901234567890
          ],
          "nested": {
            "b": true,
            "a": null
          },
          "empty": {},
          "list": []
        }

        """)
        #expect(try JSONValue.parse(out) == value)
    }

    @Test func formattingMatchesClaudeCodesOwnStyle() throws {
        // A file already in two-space style is reproduced byte for byte.
        let text = """
        {
          "attribution": {
            "commit": "",
            "pr": "",
            "sessionUrl": false
          },
          "skipWorkflowUsageWarning": true,
          "theme": "auto",
          "modelSettings": {
            "claude-opus-5-5": {
              "autoCompactWindow": 1000000
            }
          }
        }

        """
        #expect(try JSONValue.parse(text).formatted() == text)
    }

    @Test func stringEscapes() throws {
        let value = try JSONValue.parse(#"{"s": "q\" b\\ s\/ n\n t\t u\u00e9 e\ud83d\ude00 c\u0001"}"#)
        #expect(value["s"]?.stringValue == "q\" b\\ s/ n\n t\t ué e😀 c\u{01}")
        #expect(try JSONValue.parse(value.formatted()) == value)
        #expect(value.formatted().contains(#"\u0001"#))
    }

    @Test(arguments: ["", "{", "{\"a\":}", "[1,]", "{\"a\":1,}", "01", "1.", "-", "tru", "\"abc", "{\"a\" 1}", "[1] x", "\"\\x\"", "\"\\ud800\""])
    func rejectsInvalid(_ text: String) {
        #expect(throws: JSONValue.ParseError.self) { try JSONValue.parse(text) }
    }

    @Test func keepsLeadingByteOrderMarkInStrings() throws {
        let value = try JSONValue.parse("{\"\u{FEFF}k\": \"\u{FEFF}v\"}")
        #expect(value["\u{FEFF}k"]?.stringValue == "\u{FEFF}v")
        #expect(try JSONValue.parse(value.formatted()) == value)
    }

    @Test func subscriptSetKeepsPosition() throws {
        var v = try JSONValue.parse(#"{"a": 1, "b": 2, "c": 3}"#)
        v["b"] = .string("x")
        v["d"] = .bool(true)
        v["a"] = nil
        #expect(v.formatted() == "{\n  \"b\": \"x\",\n  \"c\": 3,\n  \"d\": true\n}\n")
    }
}

@Suite struct ClaudeHooksTests {
    let script = "/Users/me/Library/Application Support/Let It Cook/claude-hook.sh"

    let userSettings = try! JSONValue.parse("""
    {
      "theme": "auto",
      "hooks": {
        "PreToolUse": [
          {"matcher": "Bash", "hooks": [{"type": "command", "command": "~/bin/audit.sh"}]}
        ]
      },
      "model": "opus"
    }
    """)

    @Test func installAddsAllEventsAndKeepsOtherHooks() {
        let installed = ClaudeHooks.installing(into: userSettings, scriptPath: script)
        #expect(ClaudeHooks.isInstalled(in: installed, scriptPath: script))
        // The user's own hook is still first in PreToolUse.
        let pre = installed["hooks"]?["PreToolUse"]?.arrayValue ?? []
        #expect(pre.count == 2)
        #expect(pre.first?["matcher"]?.stringValue == "Bash")
        // Other settings and their order are untouched.
        if case .object(let members) = installed {
            #expect(members.map(\.key) == ["theme", "hooks", "model"])
        }
        for entry in ClaudeHooks.entries {
            #expect(installed["hooks"]?[entry.event] != nil)
        }
    }

    @Test func commandQuotesThePathWithSpaces() {
        let cmd = ClaudeHooks.command(scriptPath: script, state: "busy")
        #expect(cmd == "'/Users/me/Library/Application Support/Let It Cook/claude-hook.sh' busy")
    }

    @Test func installIsIdempotent() {
        let once = ClaudeHooks.installing(into: userSettings, scriptPath: script)
        let twice = ClaudeHooks.installing(into: once, scriptPath: script)
        #expect(once == twice)
    }

    @Test func removeRestoresTheOriginalExactly() {
        let installed = ClaudeHooks.installing(into: userSettings, scriptPath: script)
        #expect(ClaudeHooks.removing(from: installed, scriptPath: script) == userSettings)
        #expect(ClaudeHooks.removing(from: userSettings, scriptPath: script) == userSettings)
    }

    @Test func removeDropsHooksKeyWhenItWasOnlyOurs() throws {
        let plain = try JSONValue.parse(#"{"theme": "auto"}"#)
        let installed = ClaudeHooks.installing(into: plain, scriptPath: script)
        #expect(ClaudeHooks.removing(from: installed, scriptPath: script) == plain)
    }

    @Test func unrelatedHooksWithTheSameFilenameSurviveSetupAndRemoval() {
        let other = "/somewhere/Let It Cook/claude-hook.sh"
        let settings = ClaudeHooks.installing(into: userSettings, scriptPath: other)
        let installed = ClaudeHooks.installing(into: settings, scriptPath: script)
        #expect(ClaudeHooks.isInstalled(in: installed, scriptPath: script))
        #expect(ClaudeHooks.isInstalled(in: installed, scriptPath: other))
        #expect(ClaudeHooks.removing(from: installed, scriptPath: script) == settings)
    }

    @Test func notInstalledWhenOneEventIsMissing() {
        var installed = ClaudeHooks.installing(into: userSettings, scriptPath: script)
        var hooks = installed["hooks"]!
        hooks["Stop"] = nil
        installed["hooks"] = hooks
        #expect(!ClaudeHooks.isInstalled(in: installed, scriptPath: script))
    }

    @Test func duplicateEventKeysKeepTheUsersHooks() throws {
        // Regression: with "Stop" listed twice, removal must not collapse the user's own entry.
        let text = #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "mine.sh"}]}], "Stop": [{"hooks": [{"type": "command", "command": "'/x/Let It Cook/claude-hook.sh' idle"}]}]}}"#
        let settings = try JSONValue.parse(text)
        let removed = ClaudeHooks.removing(from: settings, scriptPath: "/x/Let It Cook/claude-hook.sh")
        #expect(removed.formatted().contains("mine.sh"))
        #expect(!removed.formatted().contains("claude-hook.sh"))
    }

    @Test(arguments: [#"{"hooks": "nope"}"#, #"{"hooks": {"Stop": {}}}"#])
    func unknownHookFormatIsLeftUntouched(_ input: String) throws {
        let odd = try JSONValue.parse(input)
        #expect(!ClaudeHooks.canInstall(in: odd))
        #expect(ClaudeHooks.installing(into: odd, scriptPath: script) == odd)
    }

    @Test func commandsMentioningOurScriptSurviveRemoval() throws {
        let settings = try JSONValue.parse(#"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo '/x/Let It Cook/claude-hook.sh' idle"}]}]}}"#)
        let path = "/Users/o'connor/Let It Cook/claude-hook.sh"
        let installed = ClaudeHooks.installing(into: settings, scriptPath: path)
        #expect(ClaudeHooks.removing(from: installed, scriptPath: path) == settings)
    }

    @Test func duplicateHooksKeysAreNeverCollapsed() throws {
        let value = try JSONValue.parse(#"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"mine"}]}]},"hooks":{"Stop":[{"hooks":[{"type":"command","command":"'/x/Let It Cook/claude-hook.sh' idle"}]}]}}"#)
        #expect(!ClaudeHooks.canInstall(in: value))
        let result = ClaudeHooks.removing(from: value, scriptPath: "/x/Let It Cook/claude-hook.sh")
        #expect(result.formatted().contains("mine"))
        #expect(!result.formatted().contains("claude-hook.sh"))
        let empty = try JSONValue.parse(#"{"hooks":{}}"#)
        #expect(ClaudeHooks.removing(from: empty, scriptPath: script) == empty)
    }
}

@Suite(.serialized) struct HookScriptTests {
    /// Simulate a versioned Claude parent with a shell symlink, without running Claude.
    func run(_ state: String, stdin: String, home: URL, parent: Bool = true) throws -> (Int32, String, String) {
        let scriptURL = home.appendingPathComponent("hook.sh")
        try ClaudeHooks.script.write(to: scriptURL, atomically: true, encoding: .utf8)
        let p = Process()
        if parent {
            let path = home.appendingPathComponent(".local/share/claude/versions/2.1.0")
            if !FileManager.default.fileExists(atPath: path.path) {
                try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.createSymbolicLink(atPath: path.path, withDestinationPath: "/bin/sh")
            }
            p.executableURL = path
            p.arguments = ["-c", #"/bin/sh "$1" "$2"; exit $?"#, "claude", scriptURL.path, state]
        } else {
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            // Even when the test suite itself was launched by Claude, no Claude process
            // can be within the hook's six-parent search.
            var args = [scriptURL.path, state]
            for _ in 0..<6 { args = ["-c", #"/bin/sh "$@"; exit $?"#, "sh"] + args }
            p.arguments = args
        }
        p.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        let input = Pipe(), out = Pipe(), err = Pipe()
        p.standardInput = input
        p.standardOutput = out
        p.standardError = err
        try p.run()
        input.fileHandleForWriting.write(Data(stdin.utf8))
        try input.fileHandleForWriting.close()
        p.waitUntilExit()
        return (p.terminationStatus,
                String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }

    func tempHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("let-it-cook-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func sessionsDir(_ home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/Let It Cook/claude-sessions")
    }

    @Test func busyCreatesMarkerAndIdleRemovesIt() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let json = #"{"session_id":"abc-123_X","hook_event_name":"PreToolUse","tool_input":{"command":"ls"}}"#
        let (status, out, err) = try run("busy", stdin: json, home: home)
        #expect(status == 0)
        #expect(out.isEmpty) // UserPromptSubmit stdout would be added to Claude's context
        #expect(err.isEmpty)
        let marker = sessionsDir(home).appendingPathComponent("abc-123_X")
        let content = try String(contentsOf: marker, encoding: .utf8)
        #expect(HookSessions.parsePid(content) > 1)
        // No temp files left behind.
        #expect(try FileManager.default.contentsOfDirectory(atPath: sessionsDir(home).path) == ["abc-123_X"])

        let (status2, out2, _) = try run("idle", stdin: json, home: home)
        #expect(status2 == 0 && out2.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func prettyPrintedInput() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let json = "{\n  \"session_id\": \"s1\",\n  \"cwd\": \"/tmp\"\n}\n"
        _ = try run("busy", stdin: json, home: home)
        #expect(FileManager.default.fileExists(atPath: sessionsDir(home).appendingPathComponent("s1").path))
    }

    @Test func unknownParentDoesNotCreateAMarker() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let (status, out, err) = try run("busy", stdin: #"{"session_id":"orphan"}"#, home: home, parent: false)
        #expect(status == 0 && out.isEmpty && err.isEmpty)
        #expect(HookSessions.readSessions(in: sessionsDir(home)).isEmpty)
    }

    @Test(arguments: [
        #"{"hook_event_name":"Stop"}"#,                              // no session id
        #"{"session_id":"../../etc/evil"}"#,                         // path traversal
        #"{"session_id":"a b"}"#,                                    // space
        #"{"session_id":123}"#,                                      // wrong type
        #"{"session_id":"partial","#,                                // interrupted JSON
        #"{"tool_input":{"content":"{\"session_id\":\"fake\"}"}}"#,  // only inside an escaped string
        "not json at all",
        "",
    ])
    func ignoresBadInput(_ json: String) throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let (status, out, err) = try run("busy", stdin: json, home: home)
        #expect(status == 0 && out.isEmpty && err.isEmpty)
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: sessionsDir(home).path)) ?? []
        #expect(entries.isEmpty)
    }

    @Test func nestedSessionIdInToolInputDoesNotHijack() throws {
        // Regression: an MCP tool with its own session_id argument appears unescaped after the real one.
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let json = #"{"session_id":"real-1","tool_name":"mcp__x","tool_input":{"session_id":"other"},"tool_response":{"session_id":"third"}}"#
        _ = try run("busy", stdin: json, home: home)
        #expect(try FileManager.default.contentsOfDirectory(atPath: sessionsDir(home).path) == ["real-1"])
    }

    @Test func nestedSessionIdWithNoTopLevelIdIsIgnored() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        _ = try run("busy", stdin: #"{"tool_input":{"session_id":"other"}}"#, home: home)
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: sessionsDir(home).path)) ?? []
        #expect(entries.isEmpty)
    }

    @Test func disabledScriptIsHarmless() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", ClaudeHooks.disabledScript]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        #expect(out.fileHandleForReading.readDataToEndOfFile().isEmpty)
    }

    @Test func realSessionIdWinsOverEscapedFake() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let json = #"{"session_id":"real-1","tool_input":{"content":"{\"session_id\":\"fake\"}"}}"#
        _ = try run("busy", stdin: json, home: home)
        #expect(try FileManager.default.contentsOfDirectory(atPath: sessionsDir(home).path) == ["real-1"])
    }

    @Test func unknownStateDoesNothing() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let (status, out, _) = try run("weird", stdin: #"{"session_id":"s"}"#, home: home)
        #expect(status == 0 && out.isEmpty)
    }

    @Test func scriptParsesInSh() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-n", "-c", ClaudeHooks.script]
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        #expect(ClaudeHooks.script.hasPrefix("#!/bin/sh\n"))
    }
}

@Suite struct HookSessionsTests {
    let now = Date(timeIntervalSince1970: 100_000)
    var scan: Date { now - 1 }

    @Test func aSilentTurnNeedsTheSameLiveClaudeSession() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let file = dir.appendingPathComponent("42.json")
        let marker = HookSession(id: "a", pid: 42, updated: now - 1200)
        func read(_ status: String, _ extra: String = "") throws -> [Int32: ClaudeSessionState] {
            let json = #"{"pid":42,"sessionId":"a","startedAt":96000000,"status":"\#(status)","statusUpdatedAt":98799000\#(extra)}"#
            try Data(json.utf8).write(to: file)
            return ClaudeSessionState.read(in: dir, pids: [42], starts: [42: now - 4001], now: now)
        }
        let live = try read("busy")
        let quiet = HookSessions.classify([marker], now: now, scanStarted: scan, live: live) { _ in now - 4001 }
        #expect(quiet.busy == [marker])
        // Stop and permission hooks delete the marker. Cached busy metadata cannot recreate it.
        let stopped = HookSessions.classify([], now: now, scanStarted: scan, live: live) { _ in now - 4001 }
        #expect(stopped.busy.isEmpty)
        let previous = HookSession(id: "b", pid: 42, updated: marker.updated)
        let other = HookSessions.classify([previous], now: now, scanStarted: scan, live: live) { _ in now - 4001 }
        #expect(other.expired == [previous] && other.busy.isEmpty)
        for state in try [read("idle"), read("waiting"), read("shell"),
                          read("busy", #","parkedJobId":"worker""#), read("busy", #","waitingFor":"input needed""#)] {
            #expect(state[42]?.isBusy == false)
        }
        let waiting = try read("waiting")
        let earlier = HookSession(id: "a", pid: 42, updated: now - 1210)
        let paused = HookSessions.classify([earlier], now: now, scanStarted: scan, live: waiting) { _ in now - 4001 }
        #expect(paused.busy.isEmpty && paused.expired.isEmpty)
        let fresh = HookSessions.classify([earlier], now: now - 1200, scanStarted: now - 1201, live: waiting) { _ in now - 4001 }
        #expect(fresh.busy.isEmpty && fresh.expired.isEmpty)
        let resumed = HookSessions.classify([marker], now: now - 1199, scanStarted: now - 1200, live: waiting) { _ in now - 4001 }
        #expect(resumed.busy == [marker])
        #expect(try read("unknown").isEmpty)
    }

    @Test func staleStatusCannotBeRenewedByHousekeepingOrPidReuse() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let file = dir.appendingPathComponent("42.json")
        let json = #"{"pid":42,"sessionId":"a","startedAt":90000000,"status":"busy","statusUpdatedAt":93000000,"updatedAt":100000000}"#
        try Data(json.utf8).write(to: file)
        func state(_ time: Date, started: Date = Date(timeIntervalSince1970: 89000)) -> ClaudeSessionState? {
            ClaudeSessionState.read(in: dir, pids: [42], starts: [42: started], now: time)[42]
        }
        #expect(state(now) == nil)
        let recent = now - 6800
        #expect(state(recent)?.isBusy == true)
        #expect(state(recent, started: now - 9000) == nil)
        #expect(state(now - 7500) == nil)
        #expect(ClaudeSessionState.read(in: dir, pids: [42], starts: [:], now: recent).isEmpty)
        for invalid in [String(json.dropLast()), json.replacingOccurrences(of: #""pid":42"#, with: #""pid":43"#)] {
            try Data(invalid.utf8).write(to: file)
            #expect(state(recent) == nil)
        }
        try Data(json.utf8).write(to: file)
        let linked = dir.appendingPathComponent("other")
        try fm.moveItem(at: file, to: linked)
        try fm.createSymbolicLink(at: file, withDestinationURL: linked)
        #expect(state(recent) == nil)
    }

    @Test func freshAndAliveIsBusy() {
        let s = HookSession(id: "a", pid: 42, updated: now - 60)
        let r = HookSessions.classify([s], now: now, scanStarted: scan) { $0 == 42 ? now - 3600 : nil }
        #expect(r.busy == [s] && r.stale.isEmpty)
    }

    @Test func deadProcessIsStale() {
        // claude crashed or was killed without firing an idle hook
        let s = HookSession(id: "a", pid: 42, updated: now - 60)
        let r = HookSessions.classify([s], now: now, scanStarted: scan) { _ in nil }
        #expect(r.stale == [s])
    }

    @Test func reusedPidIsStale() {
        // The pid now belongs to a process that started after the marker was written.
        let s = HookSession(id: "a", pid: 42, updated: now - 120)
        let r = HookSessions.classify([s], now: now, scanStarted: scan) { _ in now - 60 }
        #expect(r.stale == [s])
    }

    @Test func markerWrittenDuringScanIsNotJudgedDead() {
        // A claude that started while the process list was being taken isn't in it yet.
        let s = HookSession(id: "a", pid: 42, updated: now - 0.5)
        let r = HookSessions.classify([s], now: now, scanStarted: scan) { _ in nil }
        #expect(r.busy.isEmpty && r.stale.isEmpty)
        let next = HookSessions.classify([s], now: now + 5, scanStarted: now + 4) { _ in now - 0.6 }
        #expect(next.busy == [s])
    }

    @Test func expiredMarkerRequiresLiveToolEvidence() {
        let s = HookSession(id: "a", pid: 42, updated: now - HookSessions.maxAge)
        let live = HookSessions.classify([s], now: now, scanStarted: scan) { _ in now - 3600 }
        #expect(live.busy.isEmpty && live.expired == [s] && live.stale.isEmpty)
        let reused = HookSessions.classify([s], now: now, scanStarted: scan) { _ in now - 10 }
        #expect(reused.busy.isEmpty && reused.expired.isEmpty && reused.stale == [s])
        let dead = HookSessions.classify([s], now: now, scanStarted: scan) { _ in nil }
        #expect(dead.busy.isEmpty && dead.expired.isEmpty && dead.stale == [s])
    }

    @Test(arguments: [Int32(-1), 0, 1]) func unknownPidNeverCounts(_ pid: Int32) {
        let s = HookSession(id: "a", pid: pid, updated: now - 60)
        #expect(HookSessions.classify([s], now: now, scanStarted: scan) { _ in .distantPast }.stale == [s])
    }

    @Test func futureAndExpiredMarkersNeverCount() {
        let sessions = [now + 5, now - HookSessions.maxToolAge].map { HookSession(id: "a", pid: 42, updated: $0) }
        let result = HookSessions.classify(sessions, now: now, scanStarted: scan) { _ in .distantPast }
        #expect(result.busy.isEmpty && result.expired.isEmpty && result.stale == sessions)
    }

    @Test func cleanupPreservesAReplacementAndIgnoresUnsafeFiles() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let file = dir.appendingPathComponent("session")
        try Data("42\n".utf8).write(to: file)
        try Data("notes".utf8).write(to: dir.appendingPathComponent("README"))
        let shared = dir.appendingPathComponent("shared")
        try Data("99\n".utf8).write(to: shared)
        try fm.linkItem(at: shared, to: dir.appendingPathComponent("another"))
        try fm.createSymbolicLink(at: dir.appendingPathComponent("linked"), withDestinationURL: file)
        try fm.createDirectory(at: dir.appendingPathComponent("folder"), withIntermediateDirectories: false)
        try Data(repeating: 49, count: 100).write(to: dir.appendingPathComponent("oversize"))
        let stale = HookSessions.readSessions(in: dir)
        #expect(stale.map(\.pid) == [42])
        try Data("43\n".utf8).write(to: file, options: .atomic)
        HookSessions.delete(stale, in: dir)
        let current = HookSessions.readSessions(in: dir)
        #expect(current.map(\.pid) == [43])
        if fm.isExecutableFile(atPath: "/usr/bin/lockf") {
            let fd = open(dir.path, O_RDONLY | O_DIRECTORY)
            try #require(fd >= 0)
            defer { close(fd) }
            try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)
            HookSessions.delete(current, in: dir)
            #expect(fm.fileExists(atPath: file.path))
            try #require(flock(fd, LOCK_UN) == 0)
            HookSessions.delete(current, in: dir)
            #expect(!fm.fileExists(atPath: file.path))
            #expect(fm.fileExists(atPath: shared.path))
            #expect(fm.fileExists(atPath: dir.appendingPathComponent("README").path))
        }
    }

    @Test func ids() {
        #expect(HookSessions.isValidID("3f2a-b_c"))
        #expect(!HookSessions.isValidID("a.tmp"))
        #expect(!HookSessions.isValidID("a.12345"))
        #expect(!HookSessions.isValidID(""))
        #expect(!HookSessions.isValidID("é"))
        #expect(!HookSessions.isTempName("abc-1.12345"))
        #expect(HookSessions.isTempName("abc-1.jpL2KL"))
        #expect(!HookSessions.isTempName(".abc-1.12345"))
        #expect(!HookSessions.isTempName("abc-1"))
        #expect(!HookSessions.isTempName("abc.def"))
        #expect(!HookSessions.isTempName("../x.1"))
        #expect(HookSessions.parsePid("4242\n") == 4242)
        #expect(HookSessions.parsePid("junk") == 0)
        #expect(HookSessions.parsePid("+123") == 0)
    }
}
