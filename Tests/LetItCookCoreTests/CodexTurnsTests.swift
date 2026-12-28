import Foundation
import Testing
@testable import LetItCookCore

@Suite(.serialized) struct CodexTurnsTests {
    @Test func onlyDatedRolloutPaths() {
        let home = "/Volumes/Custom Home/sessions/"
        #expect(CodexTurns.isRolloutPath(home + "2026/12/31/rollout-sample.jsonl"))
        for path in [
            "rollout-sample.jsonl", "archive/rollout-sample.jsonl", "2026/00/01/rollout-sample.jsonl",
            "2026/12/32/rollout-sample.jsonl", "2026/12/01/other.jsonl",
            "2026/12/01/rollout-sample.jsonl.bak", "2026/12/01/rollout-sample/private.jsonl",
        ] {
            #expect(!CodexTurns.isRolloutPath(home + path))
        }
    }

    private func event(_ type: String, kind: String = "event_msg", extra: String = "", date: Date = Date()) -> Data {
        let stamp = date.ISO8601Format(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let json = #"{"timestamp":"\#(stamp)","type":"\#(kind)","payload":{"type":"\#(type)"\#(extra)}}"#
        return Data((json + "\n").utf8)
    }

    @Test(arguments: ["task_complete", "turn_completed", "turn_aborted", "turn_failed", "task_aborted", "task_failed"])
    func terminalEventsStopEvenWhenToolsArriveLate(terminal: String) {
        var turn = CodexTurns.Turn()
        turn.consume(event("task_started"))
        #expect(turn.lastActivity != nil)
        turn.consume(event(terminal))
        #expect(turn.lastActivity == nil)
        turn.consume(event("item_completed", extra: #","item":{"type":"CommandExecution"}"#))
        turn.consume(event("reasoning", kind: "response_item"))
        #expect(turn.lastActivity == nil)
        turn.consume(event("task_started"))
        #expect(turn.lastActivity != nil)
    }

    @Test func canRecognizeOngoingTurnInBoundedTail() {
        var turn = CodexTurns.Turn()
        turn.consume(event("token_count"))
        turn.consume(event("item_completed", extra: #","item":{"type":"CommandExecution"}"#))
        turn.consume(event("function_call_output", kind: "response_item", extra: #","output":{"type":"task_started"}"#))
        turn.consume(Data("not JSON".utf8))
        #expect(turn.lastActivity == nil)
        turn.consume(event("item_completed", extra: #","item":{"type":"Reasoning"}"#))
        #expect(turn.lastActivity != nil)
    }

    @Test func delayedEventsCannotCancelANewerTurn() {
        var turn = CodexTurns.Turn()
        turn.consume(event("task_started", extra: #","turn_id":"first""#))
        turn.consume(event("task_started", extra: #","turn_id":"next""#))
        turn.consume(event("turn_aborted", extra: #","turn_id":"first""#))
        turn.consume(event("exec_approval_request", extra: #","turn_id":"first""#))
        #expect(turn.lastActivity != nil)
        turn.consume(event("task_complete", extra: #","turn_id":"next""#))
        #expect(turn.lastActivity == nil)
    }

    @Test func finalAnswerEndsWorkEvenIfCompletionNeverArrives() {
        for final in [
            event("item_completed", extra: #","item":{"type":"AgentMessage","phase":"final_answer"}"#),
            event("message", kind: "response_item", extra: #","role":"assistant","phase":"final_answer""#)
        ] {
            var turn = CodexTurns.Turn()
            turn.consume(event("task_started"))
            turn.consume(event("message", kind: "response_item", extra: #","role":"user","phase":"final_answer""#))
            #expect(turn.lastActivity != nil)
            turn.consume(final)
            turn.consume(event("reasoning", kind: "response_item"))
            #expect(turn.lastActivity == nil)
            turn.consume(event("turn_started"))
            #expect(turn.lastActivity != nil)
        }
    }

    @Test func blockingRequestsPauseWorkButAsynchronousQuestionsDoNot() {
        for request in [
            event("request_permissions"), event("elicitation_request"), event("apply_patch_approval_request"),
            event("function_call", kind: "response_item", extra: #","name":"request_permissions""#),
            event("custom_tool_call", kind: "response_item", extra: #","name":"request_user_input""#)
        ] {
            var turn = CodexTurns.Turn()
            turn.consume(event("task_started"))
            turn.consume(request)
            turn.consume(event("token_count"))
            #expect(turn.lastActivity == nil)
            turn.consume(event("reasoning", kind: "response_item"))
            turn.consume(event("function_call", kind: "response_item", extra: #","name":"request_user_input_async""#))
            #expect(turn.lastActivity != nil)
        }
    }

    @Test func waitingForInputPausesUntilFreshProgress() {
        var turn = CodexTurns.Turn()
        turn.consume(event("task_started"))
        turn.consume(event("function_call", kind: "response_item", extra: #","name":"request_user_input""#))
        #expect(turn.lastActivity == nil)
        turn.consume(event("custom_tool_call", kind: "response_item"))
        #expect(turn.lastActivity != nil)
        turn.consume(event("exec_approval_request"))
        #expect(turn.lastActivity == nil)
        turn.consume(event("item_completed", extra: #","item":{"type":"AgentMessage","phase":"commentary"}"#))
        #expect(turn.lastActivity != nil)
    }

    @Test func compactionNeedsLiveEvidenceAndRespectsTerminalStates() {
        let start = Date()
        let id = #","turn_id":"A""#
        let compaction = #","item":{"type":"ContextCompaction"}"#
        var turn = CodexTurns.Turn()
        let completed = event("item_completed", extra: id + compaction, date: start + 153)
        let summary = Data(#"{"timestamp":"\#((start + 152).ISO8601Format())","type":"compacted","payload":{"replacement_history":[{"type":"task_started"}]}}"#.utf8)
        turn.consume(summary, now: start + 153)
        turn.consume(completed, now: start + 153)
        #expect(turn.lastActivity == nil)
        turn.consume(event("task_started", extra: id, date: start), now: start)
        let first = turn.lastActivity
        turn.consume(event("item_started", extra: #","turn_id":"B""# + compaction, date: start + 30), now: start + 30)
        #expect(turn.lastActivity == first)
        turn.consume(event("item_started", extra: id + compaction, date: start + 90), now: start + 90)
        #expect(turn.lastActivity?.timeIntervalSince(start) ?? 0 > 89)
        turn.consume(summary, now: start + 153)
        #expect(turn.lastActivity?.timeIntervalSince(start) ?? 0 > 150)
        turn.consume(completed, now: start + 153)
        #expect(turn.lastActivity?.timeIntervalSince(start) ?? 0 > 152)
        for stop in ["request_user_input", "exec_approval_request", "turn_aborted", "turn_failed", "task_complete"] {
            turn.consume(event("task_started", extra: id))
            turn.consume(event(stop, extra: id))
            turn.consume(summary, now: start + 153)
            turn.consume(completed, now: start + 153)
            turn.consume(event("function_call_output", kind: "response_item"))
            #expect(turn.lastActivity == nil)
        }
    }

    @Test func lateResultsCannotReviveLostEvidenceOrRollBackTheClock() {
        let now = Date()
        for result in [
            event("context_compacted", date: now),
            event("function_call_output", kind: "response_item", date: now),
            event("custom_tool_call_output", kind: "response_item", date: now)
        ] {
            var replay = CodexTurns.Turn(started: now - 60)
            replay.consume(event("task_started", date: now - 90), now: now)
            replay.consume(result, now: now)
            #expect(replay.lastActivity == nil)

            var turn = CodexTurns.Turn()
            turn.consume(event("task_started", date: now - CodexTurns.maxSilence - 1), now: now)
            let expired = turn.lastActivity
            turn.consume(result, now: now)
            #expect(turn.lastActivity == expired)
            turn.consume(event("task_started", date: now + 30), now: now + 30)
            let fresh = turn.lastActivity
            turn.consume(result, now: now + 30)
            #expect(turn.lastActivity == fresh)
        }
    }

    @Test func aTurnIdentifiedMidStreamIgnoresAnotherTurnsStop() {
        var turn = CodexTurns.Turn()
        turn.consume(event("item_completed", extra: #","turn_id":"A","item":{"type":"Reasoning"}"#))
        turn.consume(event("turn_aborted", extra: #","turn_id":"B""#))
        #expect(turn.lastActivity != nil)
        turn.consume(event("task_complete", extra: #","turn_id":"A""#))
        #expect(turn.lastActivity == nil)
    }

    @Test func burstsOfImagesAndCompactedHistoryPreserveTheOuterTurn() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("sessions/2026/12/28")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = dir.appendingPathComponent("rollout-burst.jsonl")
        try event("task_complete").write(to: url)
        let writer = try FileHandle(forWritingTo: url)
        defer { try? writer.close() }
        try writer.seekToEnd()
        var tracker = CodexTurns()
        let pids: Set<Int32> = [getpid()]
        func working(_ time: Date = Date()) -> Bool { tracker.workingPIDs(pids, now: time) == pids }
        #expect(!working())
        let now = Date()
        let image = String(repeating: "A", count: 3_731_442)
        let attachment = event("message", kind: "response_item",
                               extra: #","id":"msg_123","role":"user","content":"\#(image)""#)
        let output = event("function_call_output", kind: "response_item",
                           extra: #","call_id":"c","output":"\#(image)""#, date: now + 120)
        let summary = Data((#"{"timestamp":"\#((now + 240).ISO8601Format())","ordinal":123,"type":"compacted","payload":{"replacement_history":[{"type":"task_complete"},{"type":"task_started"}],"message":"\#(image)"}}"# + "\n").utf8)
        try writer.write(contentsOf: event("task_started", date: now) + attachment + event("function_call", kind: "response_item"))
        for _ in 0..<5 { try writer.write(contentsOf: output) }
        try writer.write(contentsOf: event("token_count"))
        #expect(working(now + 153))
        tracker = CodexTurns()
        #expect(working(now + 153))
        try writer.write(contentsOf: summary.dropLast())
        try FileManager.default.setAttributes([.modificationDate: now + 240], ofItemAtPath: url.path)
        // Neither the old start nor a partial summary can account for this.
        #expect(working(now + 690))
        #expect(!working(now + 730))
        try writer.write(contentsOf: summary.suffix(1))
        try FileManager.default.setAttributes([.modificationDate: now + 241], ofItemAtPath: url.path)
        #expect(working(now + 730))
        try writer.write(contentsOf: event("turn_aborted") + summary + attachment + output)
        #expect(!working(now + 241))
        tracker = CodexTurns()
        #expect(!working(now + 241))
        // Many large outputs can arrive between two polls, even exceeding
        // the cold recovery window. Consume every new event in order.
        try writer.write(contentsOf: event("task_started", date: now))
        for _ in 0..<10 { try writer.write(contentsOf: output) }
        #expect(working(now + 153))
        try writer.write(contentsOf: event("task_complete"))
        #expect(!working())
    }

    @Test func quietCompactionAfterImageOutputSurvivesWarmAndColdScans() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("sessions/2026/12/28")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = dir.appendingPathComponent("rollout-images.jsonl")
        try event("task_started").write(to: url)
        let writer = try FileHandle(forWritingTo: url)
        defer { try? writer.close() }
        try writer.seekToEnd()
        var tracker = CodexTurns()
        let pids: Set<Int32> = [getpid()]
        func working(_ time: Date = Date()) -> Bool { tracker.workingPIDs(pids, now: time) == pids }
        #expect(working())
        let now = Date()
        let stamp = now.ISO8601Format(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let header = #"{"timestamp":"\#(stamp)","ordinal":123,"type":"response_item","payload":{"type":"custom_tool_call_output","output":""#
        let output = Data((header + String(repeating: "A", count: 3_731_442) + "\"}}\n").utf8)
        let headerRecognized = CodexTurns.Turn.bulkHeader(output) != nil
        #expect(headerRecognized)
        try writer.write(contentsOf: event("custom_tool_call", kind: "response_item"))
        try writer.write(contentsOf: output.dropLast())
        #expect(working())
        try writer.write(contentsOf: output.suffix(1) + event("token_count"))
        #expect(working(now + 153))
        tracker = CodexTurns()
        #expect(working(now + 153))
        #expect(!working(now + CodexTurns.maxSilence + 2))
        // Stops before, after or between image records must still win.
        for stop in ["task_complete", "request_permissions", "turn_aborted"] {
            try writer.write(contentsOf: event("task_started") + output + event(stop) + output + event("token_count"))
            #expect(!working())
            tracker = CodexTurns()
            #expect(!working())
        }
        try writer.write(contentsOf: event("task_started") + output)
        #expect(working())
        try writer.write(contentsOf: event("task_complete"))
        #expect(!working())
        try writer.write(contentsOf: event("task_started") + output + event("reasoning", kind: "response_item"))
        #expect(working())
        try writer.write(contentsOf: event("message", kind: "response_item",
                                           extra: #","role":"assistant","content":"\#(String(repeating: "x", count: 650_000))","phase":"final_answer""#))
        #expect(!working())
    }

    // Exercise libproc against this test process, using only a temporary file we open here.
    @Test func tracksOnlyLiveWritersAndCompleteRecords() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("sessions/2026/01/01")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = dir.appendingPathComponent("rollout-sample.jsonl")
        try event("task_started").write(to: url)
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        var turns = CodexTurns()
        let pids: Set<Int32> = [getpid()]
        func active(_ time: Date = Date()) -> Bool { turns.workingPIDs(pids, now: time) == pids }
        #expect(!active())

        let writer = try FileHandle(forWritingTo: url)
        try writer.truncate(atOffset: 0)
        let start = event("task_started")
        try writer.write(contentsOf: start.dropLast())
        #expect(!active())
        try writer.write(contentsOf: start.suffix(1))
        #expect(active())
        #expect(active()) // cached, unchanged
        let stop = event("task_complete")
        try writer.write(contentsOf: stop.dropLast())
        #expect(active())
        #expect(active()) // Unchanged partial record preserves the last completed event.
        try writer.write(contentsOf: stop.suffix(1))
        #expect(!active())
        try writer.write(contentsOf: event("task_started", date: Date() - CodexTurns.maxSilence - 1))
        #expect(!active())
        try writer.write(contentsOf: event("task_started", date: Date() + 60))
        #expect(!active())
        #expect(!active(Date() + 70))
        try writer.write(contentsOf: event("task_started"))
        #expect(active())
        #expect(!active(Date() + CodexTurns.maxSilence + 1))

        // A discontinuity must discard earlier evidence, even when a terminal event falls
        // inside a very large record. Fresh activity after the boundary can resume tracking.
        try writer.write(contentsOf: event("task_started"))
        #expect(active())
        try writer.write(contentsOf: Data(repeating: 32, count: 600_000))
        #expect(!active())
        #expect(!active()) // The entire tail can be part of a single incomplete line.
        try writer.write(contentsOf: Data([10]))
        #expect(!active())
        try writer.write(contentsOf: event("reasoning", kind: "response_item"))
        #expect(active())
        try writer.truncate(atOffset: 0)
        #expect(!active())
        try writer.write(contentsOf: event("task_started"))
        #expect(active())
        try writer.close()
        #expect(!active())
    }

    @Test func independentWritersShareAProcessWithoutSharingState() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("sessions/2026/01/01")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func writer(_ name: String) throws -> FileHandle {
            let url = dir.appendingPathComponent("rollout-\(name).jsonl")
            try Data().write(to: url)
            return try FileHandle(forWritingTo: url)
        }
        let a = try writer("a"), b = try writer("b")
        defer { try? b.close() }
        var turns = CodexTurns()
        let pids: Set<Int32> = [getpid()]
        func active() -> Bool { turns.workingPIDs(pids, now: Date()) == pids }

        let start = event("task_started")
        try a.write(contentsOf: Data([10]) + start + Data(repeating: 32, count: 512 * 1024 - start.count))
        try b.write(contentsOf: event("task_complete"))
        #expect(active()) // A complete start exactly at the tail boundary.
        try a.close()
        #expect(!active())
        try b.write(contentsOf: event("task_started"))
        #expect(active())
    }
}
