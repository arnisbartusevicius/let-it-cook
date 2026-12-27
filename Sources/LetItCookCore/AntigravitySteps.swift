import Darwin
import Foundation
import SQLite3

/// Antigravity and agy initialize databases and checkpoint journals while idle.
/// Look only at the current step status of each live writer.
public struct AntigravitySteps: Sendable {
    private let base: URL
    static let maxSilence: TimeInterval = 10 * 60

    private struct Step: Sendable, Equatable {
        let index: Int64
        let status: Int64
        var isActive: Bool { status == 2 || status == 8 } // Running or generating
    }

    private var lastStep: [OpenFile.ID: (step: Step, changed: Date)] = [:]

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
                if isWorking(files: files, name: name, started: start, now: now) {
                    active.insert(pid)
                }
            }
        }
        lastStep = lastStep.filter { live.contains($0.key) }
        return active
    }

    mutating func isWorking(files: [OpenFile], name: String, started: Date, now: Date) -> Bool {
        let folders = name == "agy" ? ["antigravity-cli"] : ["antigravity", "antigravity-ide"]
        let dirs = folders.map { base.appendingPathComponent($0 + "/conversations").path }
        let indexed = Dictionary(files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let cutoff = max(started, now - Self.maxSilence)

        // Avoid creating sidecars on disk. Require the same writer to have all
        // three files open. A checkpoint or housekeeping write is not a step.
        let journals = files.filter {
            $0.path.hasSuffix(".db-wal") && $0.size > 32 && $0.modified <= now + 5
        }
        var active = false
        for wal in journals.sorted(by: { $0.modified > $1.modified }).prefix(8) {
            let path = String(wal.path.dropLast(4))
            let url = URL(fileURLWithPath: path)
            guard dirs.contains(url.deletingLastPathComponent().path),
                  UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
                  let db = indexed[path], let shm = indexed[path + "-shm"], shm.size >= 32768,
                  wal.id.pid == db.id.pid, shm.id.pid == db.id.pid,
                  matches(db), matches(wal), matches(shm) else { continue }
            if wal.modified < cutoff, lastStep[db.id] != nil { continue }
            guard let step = Self.readStep(in: path), matches(db), matches(wal), matches(shm) else { continue }
            // Unrelated writes must not renew an abandoned RUNNING step.
            if lastStep[db.id]?.step != step {
                lastStep[db.id] = (step, wal.modified)
            }
            if step.isActive, let changed = lastStep[db.id]?.changed, changed >= cutoff, changed <= now + 5 {
                active = true
            }
        }
        return active
    }

    private func matches(_ file: OpenFile) -> Bool {
        var info = stat()
        return lstat(file.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && info.st_uid == getuid()
            && info.st_ino == file.id.inode && UInt32(bitPattern: info.st_dev) == file.id.device
    }

    private static func readStep(in path: String) -> Step? {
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
            guard action == SQLITE_READ, let table, let column, String(cString: table) == "steps",
                  ["status", "idx"].contains(String(cString: column)) else { return SQLITE_DENY }
            return SQLITE_OK
        }, nil) == SQLITE_OK else { return nil }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let query = "SELECT idx, status FROM main.steps ORDER BY idx DESC LIMIT 1"
        guard sqlite3_prepare_v3(db, query, -1, UInt32(SQLITE_PREPARE_NO_VTAB), &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW,
              sqlite3_column_type(stmt, 0) == SQLITE_INTEGER, sqlite3_column_type(stmt, 1) == SQLITE_INTEGER else { return nil }
        return Step(index: sqlite3_column_int64(stmt, 0), status: sqlite3_column_int64(stmt, 1))
    }
}
