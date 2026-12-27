import Testing
@testable import LetItCookCore

@Suite struct AgentRecognitionTests {
    private let matcher = AgentMatcher(names: AgentMatcher.defaultNames)

    private func match(_ argv: [String]) -> String? {
        matcher.match(executablePath: "/bin/" + argv[0], argv: argv)
    }

    private func isService(_ argv: [String]) -> Bool {
        matcher.isBackgroundService(executablePath: "/bin/" + argv[0], argv: argv)
    }

    @Test(arguments: [
        ["node", "/app/server.js", "--provider", "claude"],
        ["node", "/app/test.js", "/x/@google/gemini-cli/dist/index.js"],
        ["node", "--require", "codex.js", "worker.js"],
        ["node", "--import", "codex", "worker.js"],
        ["node", "-e", "codex"],
        ["node", "--eval=1", "codex"],
        ["node", "-p1", "codex"],
        ["node", "--check", "/app/codex.js"],
        ["node", "--test", "codex.js"],
        ["node", "/x/@openai/codex/scripts/update.js"],
        ["node", "/x/@anthropic-ai/claude-code/test.js"],
        ["node", "/x/@google/gemini-cli/dist/tools.js"],
        ["node-gyp", "codex"],
        ["nodemon", "claude.js"],
        ["bundler", "aider"],
        ["python-lsp-server", "aider"],
        ["python", "train.py", "aider"],
        ["python3", "-c", "print(1)", "aider"],
        ["python3.11", "-m", "http.server", "codex"],
        ["python3.11", "-mhttp.server", "codex"],
        ["ruby", "-e", "goose"],
        ["deno", "test", "codex.ts"],
        ["bun", "run", "server.ts", "claude"],
    ])
    func unrelatedPrograms(_ argv: [String]) {
        #expect(match(argv) == nil)
    }

    @Test func standardEntryPoints() {
        #expect(match(["node", "--import", "tsx", "/app/codex.mjs", "exec"]) == "codex")
        #expect(match(["node", "--", "/x/@anthropic-ai/claude-code/cli.js"]) == "claude")
        #expect(match(["node", "/x/@qwen-code/qwen-code/dist/index.js"]) == "qwen")
        #expect(match(["deno", "run", "--allow-read", "/app/gemini.ts"]) == "gemini")
        #expect(match(["python3.12", "-I", "-m", "aider.main"]) == "aider")
        #expect(match(["python3", "-m", "aider"]) == "aider")
        #expect(match(["python3", "-maider"]) == "aider")
        #expect(match(["codex", "exec", "app-server"]) == "codex")
        #expect(!isService(["codex", "exec", "app-server"]))
        #expect(match(["claude", "--", "mcp"]) == "claude")
        #expect(match(["claude", "-p", "help"]) == "claude")
        #expect(match(["agy", "-i", "help"]) == "agy")
        #expect(match(["agy", "--prompt-interactive", "login"]) == "agy")
        #expect(AgentMatcher(names: ["custom"]).match(executablePath: "/bin/python", argv: ["python", "/opt/custom.py"]) == "custom")
    }

    @Test(arguments: [
        ["codex", "-c", "key=1", "--enable", "feature", "-c", "key=2", "exec-server"],
        ["codex", "app-server", "proxy"],
        ["codex", "app-server", "generate-ts"],
        ["codex", "login"],
        ["node", "/homebrew/bin/codex", "mcp-server"],
        ["node", "/homebrew/bin/codex", "exec-server"],
        ["claude", "auth", "status"],
        ["claude", "mcp", "serve"],
        ["claude", "--claude-in-chrome-mcp"],
        ["claude", "--version"],
        ["claude", "-v"],
        ["claude", "--type=renderer"],
        ["claude", "doctor"],
        ["agy", "login"],
        ["agy", "server", "status"],
        ["agy", "--mode", "auto", "server", "status"],
        ["agy", "--project", "test", "models"],
        ["opencode", "session", "list"],
        ["gemini-cli", "--help"],
        ["goose", "up"],
        ["goose", "postgres", "database", "up"],
        ["opencode", "models"],
    ])
    func utilities(_ argv: [String]) {
        #expect(match(argv) == nil)
        #expect(!isService(argv))
    }

    @Test(arguments: [
        ["codex", "-c", "key=1", "app-server", "--analytics-default-enabled"],
        ["codex", "app-server", "--listen", "stdio://"],
        ["node", "/homebrew/bin/codex", "--enable", "feature", "app-server"],
        ["language_server", "--override_ide_name=antigravity"],
        ["agy", "server", "run"],
        ["agy", "--hub"],
        ["agy", "agentview"],
        ["opencode", "serve"],
    ])
    func servicesAreDistinctFromAgentWork(_ argv: [String]) {
        #expect(match(argv) != nil)
        #expect(isService(argv))
    }

    @Test func antigravityRequiresKnownLocationOrIdentityFlag() {
        let path = "/work/antigravity-samples/language_server"
        #expect(matcher.match(executablePath: path, argv: [path, "--workspace", "antigravity"]) == nil)
        #expect(matcher.match(executablePath: path, argv: [path, "--app_data_dir=antigravity-ide"]) == "antigravity")
        let app = "/Applications/Antigravity.app/Contents/Resources/bin/language_server"
        #expect(matcher.isBackgroundService(executablePath: app, argv: [app, "--standalone"]))
        #expect(matcher.match(executablePath: app, argv: [app, "--standalone", "agentapi", "list"]) == nil)
    }
}
