import Foundation
import SQLite3
import Testing
@testable import LetItCookCore

// All rollout fixtures share a process and run in the serialized suite.
extension CodexTurnsTests {
    private func withRollout(_ run: (String, String, FileHandle) throws -> Void) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = home.appendingPathComponent("sessions/2026/01/02")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let id = UUID().uuidString.lowercased()
        let url = dir.appendingPathComponent("rollout-sample-\(id).jsonl")
        try Data().write(to: url)
        let writer = try FileHandle(forWritingTo: url)
        defer { try? writer.close() }
        let canonical = try #require(realpath(home.path, nil))
        defer { free(canonical) }
        try run(String(cString: canonical), id, writer)
    }

    private func append(_ payload: String, kind: String = "event_msg", to writer: FileHandle, at date: Date) throws {
        let stamp = date.ISO8601Format(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let event = #"{"timestamp":"\#(stamp)","type":"\#(kind)","payload":{\#(payload)}}"#
        try writer.write(contentsOf: Data((event + "\n").utf8))
    }

    @Test func desktopNeedsTheSameOpenTurnAndLiveHostAfterSilence() throws {
        try withRollout { home, id, writer in
            try FileManager.default.createDirectory(atPath: home + "/sqlite", withIntermediateDirectories: false)
            var history: OpaquePointer?, app: OpaquePointer?
            defer { sqlite3_close(app); sqlite3_close(history) }
            try #require(sqlite3_open(home + "/thread_history_1.sqlite", &history) == SQLITE_OK)
            try #require(sqlite3_open(home + "/sqlite/codex.db", &app) == SQLITE_OK)
            func execute(_ db: OpaquePointer?, _ query: String) throws {
                try #require(sqlite3_exec(db, query, nil, nil, nil) == SQLITE_OK)
            }

            let start = Date()
            let seconds = Int(start.timeIntervalSince1970)
            try execute(history, """
                PRAGMA journal_mode=WAL;
                CREATE TABLE thread_turns(thread_id,turn_id,status,started_at,completed_at,rollout_ordinal);
                CREATE UNIQUE INDEX latest ON thread_turns(thread_id,rollout_ordinal);
                INSERT INTO thread_turns VALUES ('\(id)','run','inProgress',\(seconds),NULL,1);
                """)
            try execute(app, """
                PRAGMA journal_mode=WAL;
                CREATE TABLE active_chat_turns(thread_id,observed_at_ms);
                INSERT INTO active_chat_turns VALUES ('another',\(seconds * 1000));
                """)
            try append(#""type":"task_started","turn_id":"run""#, to: writer, at: start)
            var scanner = CodexTurns()
            var queries = 0
            var hasHost = true
            func active(_ age: TimeInterval = 7200) -> Bool {
                scanner.workingPIDs([getpid()], now: start + age, desktop: { files, _ in
                    queries += 1
                    return CodexDesktop(writer: files, host: hasHost ? files : [], home: home)
                }, tool: { _, _ in false }).contains(getpid())
            }

            #expect(active(120))
            #expect(queries == 0)
            #expect(!active()) // In-progress history alone is insufficient.
            try execute(app, "INSERT INTO active_chat_turns VALUES ('\(id)',\((seconds - 60) * 1000))")
            #expect(!active()) // Entry belongs to an earlier turn.
            try execute(app, "UPDATE active_chat_turns SET observed_at_ms=\(seconds * 1000)")
            #expect(active())
            scanner = CodexTurns()
            #expect(active(86400)) // Cold launch during prolonged silence.
            hasHost = false
            #expect(!active())
            hasHost = true
            try execute(history, "INSERT INTO thread_turns VALUES ('\(id)','different','inProgress',\(seconds),NULL,2)")
            #expect(!active())
            try execute(history, "UPDATE thread_turns SET turn_id='run',status='completed' WHERE rollout_ordinal=2")
            #expect(!active())
            try execute(history, "UPDATE thread_turns SET status='inProgress',completed_at=123")
            #expect(!active())
            try execute(history, "DELETE FROM thread_turns WHERE rollout_ordinal=2; UPDATE thread_turns SET completed_at=NULL")
            #expect(active())
            try execute(app, "DELETE FROM active_chat_turns")
            #expect(!active()) // No new rollout bytes are needed to detect abandonment.
            try execute(app, "INSERT INTO active_chat_turns VALUES ('\(id)',\(seconds * 1000))")
            #expect(active())
            let count = queries
            try append(#""type":"exec_approval_request","turn_id":"run""#, to: writer, at: start + 7201)
            #expect(!active(7202))
            #expect(queries == count)
            try append(#""type":"task_complete","turn_id":"run""#, to: writer, at: start + 7203)
            #expect(!active(7204))
            #expect(queries == count)
        }
    }

    @Test func outstandingToolRequiresAContinuouslyOwnedCommand() throws {
        try withRollout { _, _, writer in
            let start = Date()
            var scanner = CodexTurns()
            var running = true
            var probes = 0
            func active(_ age: TimeInterval) -> Bool {
                scanner.workingPIDs([getpid()], now: start + age, desktop: { _, _ in nil }, tool: { pid, dispatched in
                    probes += 1
                    return running && pid == getpid() && abs(dispatched.timeIntervalSince(start)) < 0.01
                }).contains(getpid())
            }
            try append(#""type":"task_started""#, to: writer, at: start)
            try append(#""type":"function_call","name":"read_file","call_id":"read""#, kind: "response_item", to: writer, at: start)
            #expect(!active(601))
            #expect(probes == 0)
            try append(#""type":"function_call","name":"exec_command","call_id":"shell""#, kind: "response_item", to: writer, at: start)
            try append(#""type":"function_call_output","call_id":"read""#, kind: "response_item", to: writer, at: start)
            #expect(active(300))
            #expect(probes == 0)
            #expect(active(1200))
            #expect(active(3600))
            running = false
            #expect(!active(3604))
            running = true
            #expect(active(3608))
            try append(#""type":"function_call_output","call_id":"shell""#, kind: "response_item", to: writer, at: start + 3610)
            #expect(active(3612)) // Recently confirmed command returns to the model.
            let count = probes
            #expect(!active(4400))
            #expect(probes == count)
        }
    }

    @Test func aLeftoverProcessCannotOverrideATerminalEvent() throws {
        try withRollout { _, _, writer in
            let now = Date()
            var scanner = CodexTurns()
            func active() -> Bool {
                scanner.workingPIDs([getpid()], now: now + 800, desktop: { _, _ in nil }, tool: { _, _ in true }).contains(getpid())
            }
            for event in ["turn_aborted", "task_complete", "request_user_input", "request_permissions", "turn_failed"] {
                try append(#""type":"task_started""#, to: writer, at: now)
                try append(#""type":"custom_tool_call","name":"exec","call_id":"tool""#, kind: "response_item", to: writer, at: now)
                #expect(active())
                try append(#""type":"\#(event)""#, to: writer, at: now)
                #expect(!active())
            }
        }
    }
}
