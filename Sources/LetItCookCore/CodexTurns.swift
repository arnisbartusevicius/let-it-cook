import Darwin
import Foundation

/// Codex can leave several conversations open on a single, continuously busy app-server.
/// Inspect only session files held open for writing by a live Codex process. Never walk the
/// user's history, persist conversation data, or infer a turn from file modification alone.
public struct CodexTurns: Sendable {
    /// Includes idle writers. The absence of a busy turn on one of these is meaningful.
    public private(set) var observedPIDs: Set<Int32> = []
    private var cursors: [FileID: Cursor] = [:]
    private static let tailLimit: UInt64 = 512 * 1024
    static let maxSilence: TimeInterval = 10 * 60

    public init() {}

    public mutating func workingPIDs(_ pids: Set<Int32>, now: Date) -> Set<Int32> {
        var active: Set<Int32> = []
        var next: [FileID: Cursor] = [:]
        observedPIDs.removeAll(keepingCapacity: true)
        for pid in pids where pid > 1 {
            var bsd = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size, bsd.pbi_uid == getuid() else { continue }
            let started = Date(timeIntervalSince1970: Double(bsd.pbi_start_tvsec) + Double(bsd.pbi_start_tvusec) / 1e6)
            let cutoff = max(started, now - Self.maxSilence)
            for file in Self.rollouts(pid: pid) {
                observedPIDs.insert(pid)
                guard file.modified >= cutoff else { continue }
                var cursor = cursors[file.id] ?? Cursor()
                guard cursor.advance(file) else { continue }
                next[file.id] = cursor
                if let activity = cursor.turn.lastActivity, activity >= cutoff, activity <= now + 5 {
                    active.insert(pid)
                }
            }
        }
        cursors = next // A closed file or dead process immediately loses its evidence.
        return active
    }

    private struct FileID: Hashable, Sendable {
        let pid: Int32
        let device: UInt32
        let inode: UInt64
    }

    private struct Rollout {
        let id: FileID
        let path: String
        let size: UInt64
        let modified: Date
    }

    /// Match the dated session layout even when the user has a custom CODEX_HOME.
    static func isRolloutPath(_ path: String) -> Bool {
        path.hasSuffix(".jsonl") &&
            path.contains(#//sessions/[0-9]{4}/(?:0[1-9]|1[0-2])/(?:0[1-9]|[12][0-9]|3[01])/rollout-[^/]+\.jsonl\z/#)
    }

    private static func rollouts(pid: Int32) -> [Rollout] {
        let estimate = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard estimate > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(estimate) / stride + 32)
        let bytes = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard bytes > 0 else { return [] }

        var files: [Rollout] = []
        var node = vnode_fdinfowithpath()
        let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        for fd in fds.prefix(Int(bytes) / stride) where fd.proc_fdtype == PROX_FDTYPE_VNODE {
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &node, size) == size,
                  node.pfi.fi_openflags & UInt32(FWRITE) != 0 else { continue }
            let stats = node.pvip.vip_vi.vi_stat
            guard stats.vst_mode & S_IFMT == S_IFREG, stats.vst_uid == getuid(), stats.vst_size >= 0 else { continue }
            let path = withUnsafeBytes(of: &node.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard isRolloutPath(path) else { continue }
            files.append(Rollout(
                id: FileID(pid: pid, device: stats.vst_dev, inode: stats.vst_ino), path: path,
                size: UInt64(stats.vst_size),
                modified: Date(timeIntervalSince1970: Double(stats.vst_mtime) + Double(stats.vst_mtimensec) / 1e9)
            ))
        }
        return files
    }

    private struct Cursor: Sendable {
        var offset: UInt64 = 0
        var inspectedSize: UInt64 = 0
        var modified: Date?
        var turn = Turn()

        mutating func advance(_ file: Rollout) -> Bool {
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
            let readOffset = skipPartial ? file.size - tailLimit : offset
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
                turn.consume(bytes[start..<end], decoder: decoder)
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
                var name: String?
                var item: Item?
            }
            var timestamp: String?
            var type: String
            var payload: Payload
        }

        private(set) var lastActivity: Date?
        private var finished = false

        mutating func consume(_ data: Data, decoder: JSONDecoder = JSONDecoder()) {
            guard let record = try? decoder.decode(Record.self, from: data) else { return }
            let payload = record.payload
            switch (record.type, payload.type) {
            case ("event_msg", "task_complete"), ("event_msg", "turn_aborted"), ("event_msg", "turn_failed"):
                lastActivity = nil
                finished = true
                return
            case ("event_msg", "request_user_input"), ("event_msg", "exec_approval_request"),
                 ("event_msg", "apply_patch_approval_request"),
                 ("response_item", "function_call") where payload.name == "request_user_input":
                lastActivity = nil
                return
            case ("event_msg", "task_started"):
                finished = false
            case ("event_msg", "item_completed"):
                guard payload.item?.type == "Reasoning" ||
                        (payload.item?.type == "AgentMessage" && payload.item?.phase == "commentary") else { return }
            case ("response_item", "reasoning"), ("response_item", "function_call"), ("response_item", "custom_tool_call"):
                break
            default:
                return
            }
            // Tool completions and other housekeeping can arrive after task_complete, even
            // minutes later. Only another explicit task_started may reopen a finished session.
            guard !finished, let stamp = record.timestamp else { return }
            lastActivity = (try? Date(stamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
                ?? (try? Date(stamp, strategy: .iso8601))
        }
    }
}
