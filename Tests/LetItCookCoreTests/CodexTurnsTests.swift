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

    @Test(arguments: ["task_complete", "turn_completed", "turn_aborted", "turn_failed"])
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
