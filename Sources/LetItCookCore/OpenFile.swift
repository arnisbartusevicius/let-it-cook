import Darwin
import Foundation

/// Metadata for regular files held open for writing by a particular agent.
struct OpenFile: Sendable {
    struct ID: Hashable, Sendable {
        let pid: Int32
        let device: UInt32
        let inode: UInt64
    }

    let id: ID
    let path: String
    let size: UInt64
    let modified: Date

    static func writable(pid: Int32) -> [OpenFile] {
        guard pid > 1 else { return [] }
        let estimate = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard estimate > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(estimate) / stride + 32)
        let bytes = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard bytes > 0 else { return [] }

        var files: [OpenFile] = []
        var seen: Set<ID> = []
        var node = vnode_fdinfowithpath()
        let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        for fd in fds.prefix(Int(bytes) / stride) where fd.proc_fdtype == PROX_FDTYPE_VNODE {
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &node, size) == size,
                  node.pfi.fi_openflags & UInt32(FWRITE) != 0 else { continue }
            let stats = node.pvip.vip_vi.vi_stat
            guard stats.vst_mode & S_IFMT == S_IFREG, stats.vst_uid == getuid(), stats.vst_size >= 0 else { continue }
            let path = withUnsafeBytes(of: &node.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let id = ID(pid: pid, device: stats.vst_dev, inode: stats.vst_ino)
            guard seen.insert(id).inserted else { continue }
            files.append(OpenFile(
                id: id, path: path,
                size: UInt64(stats.vst_size),
                modified: Date(timeIntervalSince1970: Double(stats.vst_mtime) + Double(stats.vst_mtimensec) / 1e9)
            ))
        }
        return files
    }
}
