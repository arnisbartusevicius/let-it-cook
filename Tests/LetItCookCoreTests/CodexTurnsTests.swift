import Foundation
import Testing
@testable import LetItCookCore

@Suite struct CodexTurnsTests {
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

    @Test(arguments: ["task_complete", "turn_aborted", "turn_failed"])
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
        turn.consume(event("item_completed", extra: #","item":{"type":"AgentMessage","phase":"final_answer"}"#))
        turn.consume(event("function_call_output", kind: "response_item", extra: #","output":{"type":"task_started"}"#))
        turn.consume(Data("not JSON".utf8))
        #expect(turn.lastActivity == nil)
        turn.consume(event("item_completed", extra: #","item":{"type":"Reasoning"}"#))
        #expect(turn.lastActivity != nil)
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
        try Data().write(to: url)
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        var turns = CodexTurns()
        let pids: Set<Int32> = [getpid()]
        func active(_ time: Date = Date()) -> Bool { turns.workingPIDs(pids, now: time) == pids }
        #expect(!active())
        #expect(turns.observedPIDs.isEmpty)

        let writer = try FileHandle(forWritingTo: url)
        let start = event("task_started")
        try writer.write(contentsOf: start.dropLast())
        #expect(!active())
        #expect(turns.observedPIDs == pids)
        try writer.write(contentsOf: start.suffix(1))
        #expect(active())
        #expect(active()) // cached, unchanged
        let stop = event("task_complete")
        try writer.write(contentsOf: stop.dropLast())
        #expect(active())
        #expect(active()) // Unchanged partial record preserves the last completed event.
        try writer.write(contentsOf: stop.suffix(1))
        #expect(!active())
        #expect(turns.observedPIDs == pids)
        try writer.write(contentsOf: event("task_started", date: Date() - CodexTurns.maxSilence - 1))
        #expect(!active())
        try writer.write(contentsOf: event("task_started", date: Date() + 60))
        #expect(!active())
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
        #expect(turns.observedPIDs.isEmpty)
    }
}
