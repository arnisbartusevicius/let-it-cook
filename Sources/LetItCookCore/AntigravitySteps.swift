import Darwin
import Foundation
import SQLite3

/// Antigravity and agy initialize databases and checkpoint journals while idle.
/// Read only step state and byte counts from live writers.
public struct AntigravitySteps: Sendable {
    private let base: URL
    static let maxSilence: TimeInterval = 10 * 60

    enum Step: Sendable, Equatable {
        case empty
        case recorded(index: Int64, status: Int64, bytes: Int64 = 0)

        var isActive: Bool {
            guard case let .recorded(_, status, _) = self else { return false }
            return status == 2 || status == 8 // Running or generating
        }

        // A generator can stream for minutes without changing its index or
        // status. Repacking or restoring an earlier payload isn't progress.
        func keepingPeak(from previous: Step?) -> Step {
            guard case let .recorded(index, status, bytes) = self,
                  case let .recorded(oldIndex, oldStatus, peak)? = previous,
                  index == oldIndex, status == oldStatus else { return self }
            return .recorded(index: index, status: status, bytes: max(bytes, peak))
        }
    }

    private struct Revision: Sendable, Equatable {
        let id: OpenFile.ID
        let size: Int64
        let seconds: Int
        let nanoseconds: Int

        init?(_ file: OpenFile) {
            var info = stat()
            guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
                  info.st_ino == file.id.inode, UInt32(bitPattern: info.st_dev) == file.id.device else { return nil }
            id = file.id
            size = info.st_size
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    private struct Observation: Sendable {
        let step: Step
        let changed: Date
        var checked: Date
        var files: [Revision]?
        var toolSample: Date?

        func sampledTool(before now: Date) -> Bool {
            guard let toolSample else { return false }
            return (1...15).contains(now.timeIntervalSince(toolSample))
        }
    }

    private var lastStep: [OpenFile.ID: Observation] = [:]

    public init(base: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini")) {
        self.base = base
    }

    public mutating func workingPIDs(in report: AgentReport, now: Date) -> Set<Int32> {
        var active: Set<Int32> = []
        var live: Set<OpenFile.ID> = []
        for name in ["agy", "antigravity"] {
            for pid in report.pids(named: name) where pid > 1 {
                var bsd = proc_bsdinfo()
                let size = Int32(MemoryLayout<proc_bsdinfo>.size)
                guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size, bsd.pbi_uid == getuid() else { continue }
                let start = Date(timeIntervalSince1970: Double(bsd.pbi_start_tvsec) + Double(bsd.pbi_start_tvusec) / 1e6)
                let files = OpenFile.writable(pid: pid)
                live.formUnion(files.map(\.id))
                // CPU aggregates cover the whole tree. Don't attribute a nested
                // CLI or a sibling agent's build to this conversation.
                let tool = report.hasBaseline && report.agents.contains {
                    $0.pid == pid && $0.name == name && $0.members.count == 1 &&
                        $0.start == start && $0.isBusy && $0.toolFraction >= 0.10
                }
                if isWorking(files: files, name: name, started: start, now: now, busyTool: tool) {
                    active.insert(pid)
                }
            }
        }
        lastStep = lastStep.filter { live.contains($0.key) }
        return active
    }

    mutating func isWorking(files: [OpenFile], name: String, started: Date, now: Date, busyTool: Bool = false,
                            query: (String) -> Step? = Self.readStep) -> Bool {
        let folders = name == "agy" ? ["antigravity-cli"] : ["antigravity", "antigravity-ide"]
        let dirs = folders.map { base.appendingPathComponent($0 + "/conversations").path }
        let indexed = Dictionary(files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let cutoff = max(started, now - Self.maxSilence)
        let singleTool = busyTool && files.lazy.filter { file in
            file.path.hasSuffix(".db") && dirs.contains { file.path.hasPrefix($0 + "/") }
        }.prefix(2).count == 1

        // Avoid creating sidecars on disk. Require the same writer to have all
        // three files open. A checkpoint or housekeeping write is not a step.
        let journals = files.filter {
            $0.path.hasSuffix(".db-wal") && $0.size > 32 && $0.modified <= now + 5
        }
        var active = false
        var remainingQueries = 8
        for wal in journals.sorted(by: { $0.modified > $1.modified }) {
            let path = String(wal.path.dropLast(4))
            let url = URL(fileURLWithPath: path)
            guard dirs.contains(url.deletingLastPathComponent().path),
                  UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
                  let db = indexed[path], let shm = indexed[path + "-shm"], shm.size >= 32768,
                  wal.id.pid == db.id.pid, shm.id.pid == db.id.pid else { continue }
            let previous = lastStep[db.id]
            if remainingQueries == 0 && previous == nil { continue }
            let continuingTool = singleTool && previous?.sampledTool(before: now) == true
            if wal.modified < cutoff, previous != nil, !continuingTool {
                lastStep[db.id]?.toolSample = nil
                continue
            }
            func revisions() -> [Revision]? {
                guard let db = Revision(db), let wal = Revision(wal), let shm = Revision(shm),
                      wal.size > 32, shm.size >= 32768 else { return nil }
                return [db, wal, shm]
            }
            guard let before = revisions() else { continue }
            // Reuse a successful read only while the same writer holds all three unchanged files.
            // Periodic rechecks also cover filesystems with coarse timestamps.
            var observation: Observation
            if let previous, previous.files == before, (0..<30).contains(now.timeIntervalSince(previous.checked)) {
                observation = previous
            } else {
                guard remainingQueries > 0 else { continue }
                remainingQueries -= 1
                guard let current = query(path), let after = revisions() else {
                    lastStep[db.id]?.files = nil
                    lastStep[db.id]?.toolSample = nil
                    continue
                }
                // Re-reading the same step after housekeeping must never extend its lifetime.
                let step = current.keepingPeak(from: previous?.step)
                observation = previous.flatMap { $0.step == step ? $0 : nil } ??
                    Observation(step: step, changed: wal.modified, checked: now, files: nil)
                observation.checked = now
                observation.files = before == after ? after : nil
            }
            // A sustained tool can carry an already confirmed running step.
            // It cannot start one, resurrect stale state or override a prompt.
            let working = observation.step.isActive && observation.changed >= started && observation.changed <= now + 5 &&
                (observation.changed >= cutoff || (singleTool && observation.sampledTool(before: now)))
            observation.toolSample = working && singleTool ? now : nil
            lastStep[db.id] = observation
            if working { active = true }
        }
        return active
    }

    static func readStep(in path: String) -> Step? {
        let uri = URL(fileURLWithPath: path).absoluteString + "?mode=ro&readonly_shm=1"
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_URI | SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW | SQLITE_OPEN_PRIVATECACHE
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(uri, &db, flags, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 0)
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 1 << 20)
        sqlite3_progress_handler(db, 2_000, { _ in 1 }, nil)
        guard sqlite3_exec(db, "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF", nil, nil, nil) == SQLITE_OK else { return nil }
        // A future schema could replace the table with a view over other columns.
        guard sqlite3_set_authorizer(db, { _, action, table, column, _, source in
            guard source == nil else { return SQLITE_DENY }
            if action == SQLITE_SELECT { return SQLITE_OK }
            if action == SQLITE_FUNCTION, let column, ["typeof", "length"].contains(String(cString: column)) {
                return SQLITE_OK
            }
            guard action == SQLITE_READ, let table, let column, String(cString: table) == "steps",
                  ["status", "idx", "step_payload"].contains(String(cString: column)) else { return SQLITE_DENY }
            return SQLITE_OK
        }, nil) == SQLITE_OK else { return nil }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        // SQLite answers length(BLOB) from the record header. Never load a
        // step's content into the app. Older schemas may lack this column.
        let bytes = "CASE WHEN typeof(step_payload) = 'blob' THEN length(step_payload) ELSE 0 END"
        func prepare(_ expression: String) -> Bool {
            let query = "SELECT idx, status, \(expression) FROM main.steps ORDER BY idx DESC LIMIT 1"
            return sqlite3_prepare_v3(db, query, -1, UInt32(SQLITE_PREPARE_NO_VTAB), &stmt, nil) == SQLITE_OK
        }
        guard prepare(bytes) || prepare("0") else { return nil }
        let result = sqlite3_step(stmt)
        if result == SQLITE_DONE { return .empty }
        guard result == SQLITE_ROW,
              sqlite3_column_type(stmt, 0) == SQLITE_INTEGER, sqlite3_column_type(stmt, 1) == SQLITE_INTEGER else { return nil }
        return .recorded(index: sqlite3_column_int64(stmt, 0), status: sqlite3_column_int64(stmt, 1),
                         bytes: sqlite3_column_int64(stmt, 2))
    }
}
