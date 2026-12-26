import Testing
@testable import LetItCookCore

@Suite struct ProcArgsPrivacyTests {
    @Test func skipsLargeArgumentsWithoutShiftingLaterFlags() {
        let payload = String(repeating: "é", count: 513)
        let bytes = ProcArgsTests.buffer(argc: 4, exec: "/bin/codex", padding: 2,
                                        args: ["codex", "-c", payload, "app-server"], env: ["TOKEN=value"])
        #expect(ProcArgs.parse(bytes, maxArgs: 32)?.argv == ["codex", "-c", "", "app-server"])
    }

    @Test func oversizedScriptArgumentCannotMatchItsSuffix() {
        let path = "/" + String(repeating: "dir/", count: 1000) + "claude.js"
        let bytes = ProcArgsTests.buffer(argc: 3, exec: "/bin/node", padding: 0, args: ["node", path, "codex"])
        #expect(ProcArgs.parse(bytes)?.argv == ["node", "", "codex"])
    }
}
