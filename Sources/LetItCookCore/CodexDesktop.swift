import Darwin
import Foundation
import SQLite3

/// Corroborate a quiet turn using the desktop host's active chat list and
/// the writer's latest turn status. Never enumerate chats or read their text.
struct CodexDesktop {
    private let history: Database
    private let app: Database
    private let home: String

    init?(writer: [OpenFile], host: [OpenFile], home: String) {
        guard let history = Database(home + "/thread_history_1.sqlite", files: writer),
              let app = Database(home + "/sqlite/codex.db", files: host) else { return nil }
        self.history = history
        self.app = app
        self.home = home
    }

    static func find(writer: [OpenFile], parent: Int32) -> Self? {
        let suffix = "/thread_history_1.sqlite"
        guard let path = writer.first(where: { $0.path.hasSuffix(suffix) })?.path else { return nil }
        let home = String(path.dropLast(suffix.count))
        var pid = parent
        // Some installations launch the server through a helper.
        for _ in 0..<3 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
                  info.pbi_uid == getuid(), info.pbi_status == SSLEEP || info.pbi_status == SRUN else { break }
            if let desktop = Self(writer: writer, host: OpenFile.writable(pid: pid), home: home) {
                return desktop
            }
            pid = Int32(info.pbi_ppid)
        }
        return nil
    }

    func confirms(_ file: OpenFile, turn: CodexTurns.Turn, now: Date) -> Bool {
        guard let latest = turn.lastActivity, let turnID = turn.turnID,
              file.id.pid == history.db.id.pid, file.path.hasSuffix(".jsonl"),
              file.path.hasPrefix(home + "/sessions/") else { return false }
        let thread = String(file.path.dropLast(6).suffix(36))
        guard UUID(uuidString: thread) != nil else { return false }

        // observed_at_ms changes with membership, not on a timer. It must
        // belong to this launch and turn but needn't be recent.
        let observed = app.read("""
            SELECT observed_at_ms FROM main.active_chat_turns
            WHERE thread_id=?1 LIMIT 1
            """, thread: thread) { stmt -> Date? in
            guard sqlite3_column_type(stmt, 0) == SQLITE_INTEGER else { return nil }
            return Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 0)) / 1000)
        }
        guard let observed, observed >= turn.started - 1, observed <= now + 5 else { return false }

        return history.read("""
            SELECT turn_id, status, started_at, completed_at FROM main.thread_turns
            WHERE thread_id=?1 ORDER BY rollout_ordinal DESC LIMIT 1
            """, thread: thread) { stmt in
            guard sqlite3_column_type(stmt, 0) == SQLITE_TEXT, sqlite3_column_type(stmt, 1) == SQLITE_TEXT,
                  sqlite3_column_type(stmt, 2) == SQLITE_INTEGER, sqlite3_column_type(stmt, 3) == SQLITE_NULL,
                  String(cString: sqlite3_column_text(stmt, 0)) == turnID,
                  String(cString: sqlite3_column_text(stmt, 1)) == "inProgress" else { return false }
            let start = Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 2)))
            return start >= turn.started - 1 && start <= latest + 1 && observed >= start - 1
        } == true
    }

    private struct Database {
        let db: OpenFile
        let files: [OpenFile]

        init?(_ path: String, files: [OpenFile]) {
            guard let db = files.first(where: { $0.path == path }),
                  let wal = files.first(where: { $0.path == path + "-wal" && $0.id.pid == db.id.pid }),
                  let shm = files.first(where: { $0.path == path + "-shm" && $0.id.pid == db.id.pid }),
                  shm.size >= 32768 else { return nil }
            self.db = db
            self.files = [db, wal, shm]
        }

        // A replaced file isn't the one open in the agent.
        private func matches() -> Bool {
            files.allSatisfy { file in
                var info = stat()
                return lstat(file.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG &&
                    info.st_uid == getuid() && info.st_ino == file.id.inode &&
                    UInt32(bitPattern: info.st_dev) == file.id.device
            }
        }

        func read<T>(_ sql: String, thread: String, row: (OpaquePointer) -> T?) -> T? {
            guard matches() else { return nil }
            let uri = URL(fileURLWithPath: db.path).absoluteString + "?mode=ro&readonly_shm=1"
            let flags = SQLITE_OPEN_URI | SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW | SQLITE_OPEN_PRIVATECACHE
            var handle: OpaquePointer?
            defer { sqlite3_close(handle) }
            guard sqlite3_open_v2(uri, &handle, flags, nil) == SQLITE_OK else { return nil }
            sqlite3_limit(handle, SQLITE_LIMIT_LENGTH, 1 << 20)
            sqlite3_busy_timeout(handle, 0)
            sqlite3_progress_handler(handle, 8_000, { _ in 1 }, nil)
            guard sqlite3_exec(handle, "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF", nil, nil, nil) == SQLITE_OK,
                  sqlite3_set_authorizer(handle, { _, action, table, column, _, source in
                      guard source == nil else { return SQLITE_DENY }
                      if action == SQLITE_SELECT { return SQLITE_OK }
                      guard action == SQLITE_READ, let table, let column else { return SQLITE_DENY }
                      switch String(cString: table) {
                      case "active_chat_turns":
                          return ["thread_id", "observed_at_ms"].contains(String(cString: column)) ? SQLITE_OK : SQLITE_DENY
                      case "thread_turns":
                          let fields = ["thread_id", "turn_id", "status", "started_at", "completed_at", "rollout_ordinal"]
                          return fields.contains(String(cString: column)) ? SQLITE_OK : SQLITE_DENY
                      default: return SQLITE_DENY
                      }
                  }, nil) == SQLITE_OK else { return nil }
            return thread.withCString { key in
                var stmt: OpaquePointer?
                defer { sqlite3_finalize(stmt) }
                guard sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_NO_VTAB), &stmt, nil) == SQLITE_OK,
                      let stmt, sqlite3_bind_text(stmt, 1, key, -1, nil) == SQLITE_OK,
                      sqlite3_step(stmt) == SQLITE_ROW, matches() else { return nil }
                return row(stmt)
            }
        }
    }
}
