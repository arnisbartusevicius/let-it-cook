import Darwin
import Foundation
import LetItCookCore

enum ProcessScanner {
    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), UInt64(max(info.denom, 1)))
    }()

    private static let argMax: Int = {
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctl(&mib, 2, &value, &size, nil, 0) == 0 && value > 0 ? Int(value) : 1 << 20
    }()

    /// Every process owned by the current user, with its arguments and CPU time.
    static func snapshot() -> [ProcSample] {
        let uid = getuid()
        let ownPid = getpid()

        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 256)
        let count = pids.withUnsafeMutableBytes { buf in
            proc_listallpids(buf.baseAddress, Int32(buf.count))
        }
        guard count > 0 else { return [] }

        var argsBuffer = [UInt8](repeating: 0, count: argMax)
        var samples: [ProcSample] = []
        samples.reserveCapacity(Int(count))

        for pid in pids.prefix(min(Int(count), pids.count)) where pid > 0 && pid != ownPid {
            var bsd = proc_bsdinfo()
            let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize) == bsdSize, bsd.pbi_uid == uid else { continue }
            // Skip processes whose CPU time can't be read rather than recording 0, which would make
            // their whole lifetime CPU look new on the next scan.
            guard let cpu = cpuNanos(pid) else { continue }

            var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
            var size = argsBuffer.count
            let gotArgs = argsBuffer.withUnsafeMutableBytes { buf in
                sysctl(&mib, 3, buf.baseAddress, &size, nil, 0) == 0
            }
            guard gotArgs,
                  let parsed = argsBuffer.withUnsafeBufferPointer({ ProcArgs.parse(buffer: .init(rebasing: $0.prefix(size)), maxArgs: 32) })
            else { continue }

            let start = Date(timeIntervalSince1970: TimeInterval(bsd.pbi_start_tvsec) + TimeInterval(bsd.pbi_start_tvusec) / 1_000_000)
            samples.append(ProcSample(
                pid: pid,
                ppid: Int32(bsd.pbi_ppid),
                executablePath: parsed.executablePath,
                argv: parsed.argv,
                ownNanos: cpu.own,
                childNanos: cpu.children,
                startTime: start
            ))
        }
        return samples
    }

    private static func cpuNanos(_ pid: pid_t) -> (own: UInt64, children: UInt64)? {
        var usage = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &usage) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        guard result == 0 else { return nil }
        // rusage_info times are in Mach absolute time units (not nanoseconds on Apple Silicon).
        return (
            nanos(usage.ri_user_time &+ usage.ri_system_time),
            nanos(usage.ri_child_user_time &+ usage.ri_child_system_time)
        )
    }

    private static func nanos(_ ticks: UInt64) -> UInt64 {
        // Divide first when large so the multiplication can't overflow.
        if ticks > UInt64.max / max(timebase.numer, 1) {
            return ticks / timebase.denom * timebase.numer
        }
        return ticks * timebase.numer / timebase.denom
    }
}
