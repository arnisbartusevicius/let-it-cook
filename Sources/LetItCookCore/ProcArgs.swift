import Foundation

/// Parses the buffer returned by `sysctl(CTL_KERN, KERN_PROCARGS2, pid)`.
///
/// Layout: `int32 argc`, the executable path (NUL-terminated), NUL padding,
/// then `argc` NUL-terminated argument strings, then the environment (ignored).
public enum ProcArgs {
    public struct Parsed: Equatable, Sendable {
        public var executablePath: String
        public var argv: [String]
    }

    public static func parse(_ bytes: [UInt8], maxArgs: Int = 4) -> Parsed? {
        bytes.withUnsafeBufferPointer { parse(buffer: $0, maxArgs: maxArgs) }
    }

    /// The kernel buffer also contains the environment. Decode argv in place without
    /// duplicating the whole buffer for every process.
    public static func parse(buffer bytes: UnsafeBufferPointer<UInt8>, maxArgs: Int) -> Parsed? {
        guard bytes.count >= 4 else { return nil }
        let argc = bytes.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(as: Int32.self)) }
        guard argc >= 0 else { return nil }

        var index = 4
        func readCString(limit: Int = .max) -> String? {
            guard index < bytes.count else { return nil }
            let start = index
            let end = bytes[start...].firstIndex(of: 0) ?? bytes.count
            index = end + 1
            // Skip long prompts and config payloads without shifting argument positions.
            guard end - start <= limit else { return "" }
            return String(decoding: bytes[start..<end], as: UTF8.self)
        }

        guard let exec = readCString() else { return nil }
        while index < bytes.count, bytes[index] == 0 { index += 1 }

        var argv: [String] = []
        let wanted = min(Int(argc), maxArgs)
        while argv.count < wanted, let arg = readCString(limit: 1024) {
            argv.append(arg)
        }
        return Parsed(executablePath: exec, argv: argv)
    }
}
