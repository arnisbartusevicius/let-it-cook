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
        workingPIDs(pids, now: now, desktop: CodexDesktop.find, tool: LiveTool.isRunning)
    }

    mutating func workingPIDs(_ pids: Set<Int32>, now: Date,
                              desktop: ([OpenFile], Int32) -> CodexDesktop?,
                              tool: (Int32, Date) -> Bool) -> Set<Int32> {
        var active: Set<Int32> = []
        var next: [OpenFile.ID: Cursor] = [:]
        for pid in pids where pid > 1 {
            var bsd = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size, bsd.pbi_uid == getuid(),
                  bsd.pbi_status == SSLEEP || bsd.pbi_status == SRUN else { continue }
            let started = Date(timeIntervalSince1970: Double(bsd.pbi_start_tvsec) + Double(bsd.pbi_start_tvusec) / 1e6)
            let cutoff = max(started, now - Self.maxSilence)
            let files = OpenFile.writable(pid: pid)
            var quiet: [(OpenFile, Turn)] = []
            let rollouts = files.filter { $0.modified >= started && Self.isRolloutPath($0.path) }
            for file in rollouts.sorted(by: { $0.modified > $1.modified }) {
                if active.contains(pid), file.modified < cutoff, cursors[file.id] == nil { continue }
                var cursor = cursors[file.id] ?? Cursor(started: started)
                if cursor.turn.started != started { cursor = Cursor(started: started) }
                guard cursor.advance(file, now: now) else { continue }
                next[file.id] = cursor
                guard let activity = cursor.turn.lastActivity, activity <= now + 5 else { continue }
                if activity >= cutoff {
                    active.insert(pid)
                } else {
                    quiet.append((file, cursor.turn))
                }
            }
            // A single busy thread is sufficient. Pay for deeper checks only
            // when every known turn on the server has gone quiet.
            guard !active.contains(pid), !quiet.isEmpty else { continue }
            var confirmed = quiet.first { _, turn in turn.shellCalls.values.contains { tool(pid, $0) } }
            if confirmed == nil, quiet.contains(where: { $0.1.turnID != nil }),
               let host = desktop(files, Int32(bsd.pbi_ppid)) {
                confirmed = quiet.first { host.confirms($0.0, turn: $0.1, now: now) }
            }
            if let (file, _) = confirmed {
                next[file.id]?.confirm(at: now)
                active.insert(pid)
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
        private var offset: UInt64 = 0
        private var inspectedSize: UInt64 = 0
        private var modified: Date?
        private var pending: Turn.Bulk?
        private(set) var turn: Turn

        init(started: Date) {
            turn = Turn(started: started)
        }

        mutating func confirm(at now: Date) { turn.lastConfirmed = now }

        // Cold starts normally need a small tail. A single screenshot can bury
        // the most recent event under several MB of output. Bound recovery even
        // for sessions with gigabytes of history.
        private static let recoveryLimit: UInt64 = 32 * 1024 * 1024
        private static let inspectHeaderAt = 32 * 1024
        private static let decodeLimit = 8 * 1024 * 1024

        mutating func advance(_ file: OpenFile, now: Date) -> Bool {
            if inspectedSize == file.size, modified == file.modified { return true }
            if file.size <= inspectedSize {
                self = Cursor(started: turn.started)
            }
            inspectedSize = file.size
            modified = file.modified
            guard file.size > 0 else { return true }

            let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { return false }
            defer { close(fd) }
            var st = stat()
            guard fstat(fd, &st) == 0, st.st_ino == file.id.inode, UInt32(bitPattern: st.st_dev) == file.id.device,
                  st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid(), st.st_size >= file.size else { return false }

            if offset == 0 && file.size > 32 * 1024 {
                // A desktop server can retain dozens of completed conversations.
                // Most can be settled from the last few records alone.
                guard readTail(fd, limit: 32 * 1024, now: now) else { return false }
                if turn.hasDecision && (turn.lastActivity == nil || turn.turnID != nil) { return true }
                guard readTail(fd, limit: tailLimit, now: now) else { return false }
                // Stops and approval prompts are conclusive too.
                if file.size <= tailLimit || turn.hasDecision { return true }
                return readTail(fd, limit: Self.recoveryLimit, now: now)
            }
            return read(fd, now: now)
        }

        private mutating func readTail(_ fd: Int32, limit: UInt64, now: Date) -> Bool {
            turn = Turn(started: turn.started)
            // Include the byte before the window. An event starting exactly at
            // the boundary is complete if the preceding byte is a newline.
            offset = inspectedSize > limit ? inspectedSize - limit - 1 : 0
            pending = inspectedSize > limit ? .ignore : nil
            return read(fd, now: now)
        }

        private mutating func read(_ fd: Int32, now: Date) -> Bool {
            let decoder = JSONDecoder()
            var line = Data()
            var position = offset
            let capacity = Int(min(inspectedSize - offset, 128 * 1024))
            var bytes = Data(count: capacity)
            while position < inspectedSize {
                let count = Int(min(inspectedSize - position, UInt64(capacity)))
                let n = bytes.withUnsafeMutableBytes { pread(fd, $0.baseAddress, count, off_t(position)) }
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return false }
                bytes.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                    let base = buffer.baseAddress!
                    var i = 0
                    while i < n {
                        let newline = memchr(base + i, 10, n - i)
                        let j = newline.map { base.distance(to: $0) } ?? n
                        append(base + i, count: j - i, to: &line)
                        if newline != nil {
                            if let pending {
                                turn.consume(pending, now: now)
                            } else {
                                turn.consume(line, decoder: decoder, now: now)
                            }
                            offset = position + UInt64(j + 1)
                            pending = nil
                            line.removeAll(keepingCapacity: true)
                        }
                        i = j + 1
                    }
                }
                position += UInt64(n)
            }
            // Never store partial chat data. For an identified bulk record we
            // can safely resume at the next byte and wait for its newline.
            if pending != nil { offset = position }
            return true
        }

        private mutating func append(_ bytes: UnsafeRawPointer, count: Int, to line: inout Data) {
            guard pending == nil else { return }
            let previous = line.count
            line.append(bytes.assumingMemoryBound(to: UInt8.self), count: count)
            if previous < Self.inspectHeaderAt && line.count >= Self.inspectHeaderAt {
                pending = Turn.bulkHeader(line)
            }
            // A large unrecognized event may still contain a final answer.
            // If we can't inspect it safely, don't carry work across the gap.
            let corrupt = line.count > tailLimit && line.first != UInt8(ascii: "{")
            if pending == nil && (corrupt || line.count > Self.decodeLimit) {
                pending = .ignore
                turn = Turn(started: turn.started)
            }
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
                var type: String?
                var turn_id: String?
                var name: String?
                var call_id: String?
                var item: Item?
                var role: String?
                var phase: String?
            }
            var timestamp: String?
            var type: String
            var payload: Payload
        }

        enum Bulk: Sendable {
            case ignore
            case continuation(Date)
            case result(Date, String?)
        }

        // Match only the fixed outer header. Never search inside quoted output
        // or replacement history for events. A header can only refresh an
        // existing turn, and only after the record's newline arrives.
        static func bulkHeader(_ data: Data) -> Bulk? {
            let header = String(decoding: data.prefix(512), as: UTF8.self)
            guard let envelope = header.prefixMatch(of: #/\{"timestamp":"([0-9T:.+Z-]+)",(?:"ordinal":[0-9]+,)?"type":/#) else { return nil }
            let rest = header[envelope.range.upperBound...]
            if rest.hasPrefix(#""event_msg","payload":{"type":"user_message","#) { return .ignore }
            if !rest.hasPrefix(#""compacted","payload":{"#) {
                guard let item = rest.prefixMatch(of: #/"response_item","payload":\{"type":/#) else { return nil }
                let payload = rest[item.range.upperBound...]
                if payload.prefixMatch(of: #/"message",(?:"id":(?:null|"[A-Za-z0-9_-]+"),)?"role":"(?:user|developer|system)",/#) != nil {
                    return .ignore
                }
                guard let output = payload.prefixMatch(of: #/"(?:function_call_output|custom_tool_call_output)",(?:"id":(?:null|"[A-Za-z0-9_-]+"),)?(?:"call_id":"([A-Za-z0-9_-]+)",)?"output":/#) else { return nil }
                return date(String(envelope.1)).map { .result($0, output.1.map(String.init)) } ?? .ignore
            }
            return date(String(envelope.1)).map(Bulk.continuation) ?? .ignore
        }

        private static func date(_ stamp: String) -> Date? {
            (try? Date(stamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
                ?? (try? Date(stamp, strategy: .iso8601))
        }

        let started: Date
        private(set) var lastActivity: Date?
        private var finished = false
        private var waiting = false
        private(set) var turnID: String?
        private(set) var shellCalls: [String: Date] = [:]
        var lastConfirmed: Date?
        var hasDecision: Bool { finished || waiting || lastActivity != nil }

        init(started: Date = .distantPast) {
            self.started = started
        }

        mutating func consume(_ bulk: Bulk, now: Date) {
            let time: Date
            switch bulk {
            case .ignore: return
            case .result(let stamp, let id):
                shellCalls.removeValue(forKey: id ?? "")
                time = stamp
            case .continuation(let stamp): time = stamp
            }
            // A long tool can finish after the ordinary window. A recent
            // positive check bridges its return, never silence by itself.
            guard let lastActivity, time >= lastActivity, time <= now + 5 else { return }
            let justConfirmed = lastConfirmed.map { (-5...15).contains(time.timeIntervalSince($0)) } ?? false
            guard time.timeIntervalSince(lastActivity) <= maxSilence || justConfirmed else { return }
            self.lastActivity = time
        }

        mutating func consume(_ data: Data, decoder: JSONDecoder = JSONDecoder(), now: Date = Date()) {
            guard let record = try? decoder.decode(Record.self, from: data) else { return }
            let payload = record.payload
            let startsTurn = record.type == "event_msg" && (payload.type == "task_started" || payload.type == "turn_started")
            if startsTurn {
                self = Turn(started: started)
                turnID = payload.turn_id
            } else {
                // A previous tool or aborted turn can finish after a new prompt was submitted.
                guard !finished else { return }
                if let turnID, let id = payload.turn_id, id != turnID { return }
            }
            var time: Date? { record.timestamp.flatMap(Self.date) }
            defer {
                if lastActivity == nil {
                    shellCalls.removeAll()
                    lastConfirmed = nil
                }
            }
            var shell = false
            switch (record.type, payload.type) {
            case ("event_msg", "task_complete"), ("event_msg", "turn_completed"),
                 ("event_msg", "task_failed"), ("event_msg", "task_aborted"),
                 ("event_msg", "turn_aborted"), ("event_msg", "turn_failed"),
                 ("event_msg", "item_completed") where payload.item?.type == "AgentMessage" && payload.item?.phase == "final_answer",
                 ("response_item", "message") where payload.role == "assistant" && payload.phase == "final_answer":
                lastActivity = nil
                finished = true
                return
            case ("event_msg", "request_user_input"), ("event_msg", "exec_approval_request"),
                 ("event_msg", "apply_patch_approval_request"), ("event_msg", "request_permissions"),
                 ("event_msg", "elicitation_request"):
                waiting = true
                lastActivity = nil
                return
            case ("event_msg", "task_started"), ("event_msg", "turn_started"), ("response_item", "reasoning"):
                break
            case ("response_item", "message") where payload.role == "assistant" && payload.phase == "commentary":
                break
            case ("event_msg", "item_started") where payload.item?.type == "ContextCompaction":
                guard !waiting else { return }
            case ("response_item", "function_call_output"), ("response_item", "custom_tool_call_output"):
                shellCalls.removeValue(forKey: payload.call_id ?? "")
                if let time { consume(.continuation(time), now: now) }
                return
            case ("compacted", _), ("event_msg", "context_compacted"),
                 ("event_msg", "item_completed") where payload.item?.type == "ContextCompaction":
                // Compaction can refresh known work but cannot start a turn.
                if let time { consume(.continuation(time), now: now) }
                return
            case ("event_msg", "item_completed"):
                guard payload.item?.type == "Reasoning" ||
                        (payload.item?.type == "AgentMessage" && payload.item?.phase == "commentary") else { return }
            case ("response_item", "function_call"), ("response_item", "custom_tool_call"):
                if payload.name == "request_user_input" || payload.name == "request_permissions" {
                    waiting = true
                    lastActivity = nil
                    return
                }
                if let name = payload.name {
                    shell = ["exec_command", "shell_command", "shell", "exec", "functions.exec"].contains(name)
                }
            default:
                return
            }
            // A replayed record predating this writer cannot anchor a new
            // turn. Never let a delayed result move the activity clock back.
            guard let time, time >= started, time <= now + 5, time >= (lastActivity ?? .distantPast) else { return }
            if turnID == nil { turnID = payload.turn_id }
            if shell, shellCalls.count < 8, (payload.call_id?.utf8.count ?? 0) <= 256 {
                shellCalls[payload.call_id ?? ""] = time
            }
            waiting = false
            lastActivity = time
        }
    }
}
