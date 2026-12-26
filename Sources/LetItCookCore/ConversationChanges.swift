import Foundation

/// Antigravity's language server also handles completions, indexing and background maintenance.
/// Look only at file metadata for its conversation stores. Never open a conversation database.
public struct ConversationChanges: Sendable {
    private let base: URL
    private var previous: [String: [String: Int]] = [:]
    private var previousTime: Date?

    public init(base: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini")) {
        self.base = base
    }

    /// Require growth between two live observations. Old sessions, a database touch, a WAL
    /// checkpoint and opening an existing workspace aren't evidence that an agent is working.
    public mutating func update(names: Set<String>, now: Date = Date()) -> Set<String> {
        var next: [String: [String: Int]] = [:]
        var changed: Set<String> = []
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .creationDateKey]
        for name in names.intersection(["antigravity", "agy"]) {
            let folders = name == "agy" ? ["antigravity-cli"] : ["antigravity", "antigravity-ide"]
            for folder in folders {
                let url = base.appendingPathComponent(folder).appendingPathComponent("conversations")
                guard let files = try? FileManager.default.contentsOfDirectory(
                    at: url, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
                ) else { continue }
                var sizes: [String: Int] = [:]
                var growing: Set<String> = []
                for file in files where ["db", "pb", "db-wal"].contains(file.pathExtension) {
                    guard let info = try? file.resourceValues(forKeys: keys),
                          info.isRegularFile == true, let size = info.fileSize else { continue }
                    let filename = file.lastPathComponent
                    sizes[filename] = size
                    guard let prior = previous[folder], let last = previousTime,
                          (0...15).contains(now.timeIntervalSince(last)), size > 0 else { continue }
                    if let original = prior[filename] {
                        if size > original { growing.insert(filename) }
                    } else if let created = info.creationDate, created >= last && created <= now {
                        growing.insert(filename)
                    }
                }
                next[folder] = sizes
                for file in growing {
                    // A checkpoint copies data from the WAL into the main database.
                    let wal = file + "-wal"
                    if file.hasSuffix(".db"), sizes[wal] != nil || previous[folder]?[wal] != nil { continue }
                    changed.insert(name)
                }
            }
        }
        previous = next
        previousTime = now
        return changed
    }
}
