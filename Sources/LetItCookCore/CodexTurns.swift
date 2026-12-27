import Darwin
import Foundation

/// Codex can leave several conversations open on a single, continuously busy app-server.
/// Inspect only session files held open for writing by a live Codex process. Never walk the
/// user's history, persist conversation data, or infer a turn from file modification alone.
public struct CodexTurns: Sendable {
    private var cursors: [OpenFile.ID: Cursor] = [:]
    private static let tailLimit: UInt64 = 512 * 1024
    static let maxSilence: TimeInterval = 10 * 60

    public init() {}

    public mutating func workingPIDs(_ pids: Set<Int32>, now: Date) -> Set<Int32> {
        var active: Set<Int32> = []
        var next: [OpenFile.ID: Cursor] = [:]
        for pid in pids where pid > 1 {
            var bsd = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size, bsd.pbi_uid == getuid() else { continue }
            let started = Date(timeIntervalSince1970: Double(bsd.pbi_start_tvsec) + Double(bsd.pbi_start_tvusec) / 1e6)
            let cutoff = max(started, now - Self.maxSilence)
            for file in OpenFile.writable(pid: pid) where Self.isRolloutPath(file.path) {
                guard file.modified >= cutoff else { continue }
                var cursor = cursors[file.id] ?? Cursor()
                guard cursor.advance(file, now: now) else { continue }
                next[file.id] = cursor
                if let activity = cursor.turn.lastActivity, activity >= cutoff, activity <= now + 5 {
                    active.insert(pid)
                }
            }
        }
        cursors = next // A closed file or dead process immediately loses its evidence.
        return active
    }

    /// Match the dated session layout even when the user has a custom CODEX_HOME.
    static func isRolloutPath(_ path: String) -> Bool {
        path.hasSuffix(".jsonl") &&
            path.contains(#//sessions/[0-9]{4}/(?:0[1-9]|1[0-2])/(?:0[1-9]|[12][0-9]|3[01])/rollout-[^/]+\.jsonl\z/#)
    }

    private struct Cursor: Sendable {
        var offset: UInt64 = 0
        var inspectedSize: UInt64 = 0
        var modified: Date?
        var turn = Turn()

        mutating func advance(_ file: OpenFile, now: Date) -> Bool {
            if inspectedSize == file.size, modified == file.modified { return true }
            if file.size <= inspectedSize || file.size - offset > tailLimit {
                // Initial scan, truncation, or a very large write. Don't carry activity across a
                // gap that might have included a stop. A fresh model step can still confirm work.
                self = Cursor()
            }
            inspectedSize = file.size
            modified = file.modified
            if file.size == 0 { return true }
            let skipPartial = file.size - offset > tailLimit
            // Include the byte before the tail. A complete line exactly on the boundary
            // must still be parsed, especially if it contains a stop or approval request.
            let readOffset = skipPartial ? file.size - tailLimit - 1 : offset
            let count = Int(file.size - readOffset)

            let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { return false }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var st = stat()
            guard fstat(fd, &st) == 0, st.st_ino == file.id.inode, UInt32(bitPattern: st.st_dev) == file.id.device,
                  (try? handle.seek(toOffset: readOffset)) != nil,
                  let bytes = try? handle.read(upToCount: count), bytes.count == count else { return false }
            // Commit only through complete lines. Retry partial records when the file changes.
            var start = bytes.startIndex
            if skipPartial {
                guard let end = bytes.firstIndex(of: 10) else { return true }
                start = end + 1
            }
            let decoder = JSONDecoder()
            while let end = bytes[start...].firstIndex(of: 10) {
                turn.consume(bytes[start..<end], decoder: decoder, now: now)
                start = end + 1
            }
            offset = readOffset + UInt64(start - bytes.startIndex)
            return true
        }
    }

    /// Decode just the envelope. A tool result quoting a lifecycle event cannot affect the state.
    struct Turn: Sendable {
        private struct Record: Decodable {
            struct Payload: Decodable {
                struct Item: Decodable {
                    var type: String?
                    var phase: String?
                }
                var type: String
                var turn_id: String?
                var name: String?
                var item: Item?
                var role: String?
                var phase: String?
            }
            var timestamp: String?
            var type: String
            var payload: Payload
        }

        private(set) var lastActivity: Date?
        private var finished = false
        private var turnID: String?

        mutating func consume(_ data: Data, decoder: JSONDecoder = JSONDecoder(), now: Date = Date()) {
            guard let record = try? decoder.decode(Record.self, from: data) else { return }
            let payload = record.payload
            let startsTurn = record.type == "event_msg" && (payload.type == "task_started" || payload.type == "turn_started")
            if startsTurn {
                turnID = payload.turn_id
                lastActivity = nil
                finished = false
            } else {
                // A previous tool or aborted turn can finish after a new prompt was submitted.
                guard !finished else { return }
                if let turnID, let id = payload.turn_id, id != turnID { return }
            }
            switch (record.type, payload.type) {
            case ("event_msg", "task_complete"), ("event_msg", "turn_completed"),
                 ("event_msg", "turn_aborted"), ("event_msg", "turn_failed"),
                 ("event_msg", "item_completed") where payload.item?.type == "AgentMessage" && payload.item?.phase == "final_answer",
                 ("response_item", "message") where payload.role == "assistant" && payload.phase == "final_answer":
                lastActivity = nil
                finished = true
                return
            case ("event_msg", "request_user_input"), ("event_msg", "exec_approval_request"),
                 ("event_msg", "apply_patch_approval_request"), ("event_msg", "request_permissions"),
                 ("event_msg", "elicitation_request"):
                lastActivity = nil
                return
            case ("event_msg", "task_started"), ("event_msg", "turn_started"), ("response_item", "reasoning"):
                break
            case ("event_msg", "item_completed"):
                guard payload.item?.type == "Reasoning" ||
                        (payload.item?.type == "AgentMessage" && payload.item?.phase == "commentary") else { return }
            case ("response_item", "function_call"), ("response_item", "custom_tool_call"):
                if payload.name == "request_user_input" || payload.name == "request_permissions" {
                    lastActivity = nil
                    return
                }
            default:
                return
            }
            guard let stamp = record.timestamp else { return }
            let time = (try? Date(stamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
                ?? (try? Date(stamp, strategy: .iso8601))
            // Discard a future timestamp at read time. It can't become work on a later tick.
            guard let time, time <= now + 5 else { return }
            lastActivity = time
        }
    }
}
