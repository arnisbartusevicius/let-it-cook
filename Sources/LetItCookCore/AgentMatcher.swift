import Foundation

/// Identifies agent entry points. An agent process can be idle, or host many sessions.
public struct AgentMatcher: Sendable {
    public static let defaultNames = ["claude", "codex", "gemini", "antigravity", "agy", "aider", "opencode", "goose", "amp", "cursor-agent", "droid", "qwen"]
    static let sessionAgents: Set<String> = ["agy", "antigravity", "codex"]

    public var names: Set<String>

    public init(names: some Sequence<String>) {
        self.names = Set(names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
    }

    /// Parses a comma or whitespace separated list as typed in settings.
    public static func parseList(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
    }

    public func match(executablePath: String, argv: [String]) -> String? {
        identify(executablePath, argv)?.name
    }

    /// These processes can stay alive and use CPU for maintenance with no turn running.
    public func isBackgroundService(executablePath: String, argv: [String]) -> Bool {
        identify(executablePath, argv)?.service == true
    }

    private typealias Match = (name: String, service: Bool)

    private func identify(_ path: String, _ argv: [String]) -> Match? {
        guard !names.isEmpty else { return nil }
        let executable = baseName(path)
        let launchName = argv.first.map(baseName) ?? ""
        let args = argv.dropFirst()

        if executable == "language_server" || executable.hasPrefix("language_server_") {
            guard !args.contains("agentapi") else { return nil }
            if names.contains("antigravity"), isAntigravity(path, args) {
                return classify("antigravity", args, server: true)
            }
        }

        // argv[0] preserves the launcher name for e.g. ~/.local/share/claude/versions/2.x.y.
        if let name = enabled(executable) ?? enabled(launchName) {
            return classify(name, args)
        }

        guard let runtime = interpreter(executable) ?? interpreter(launchName) else { return nil }
        return script(runtime, args)
    }

    private func enabled(_ name: String) -> String? {
        if names.contains(name) { return name }
        if name == "gemini-cli", names.contains("gemini") { return "gemini" }
        return nil
    }

    private func baseName(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return path }
        return String(path[path.index(after: slash)...])
    }

    private func isAntigravity(_ path: String, _ args: ArraySlice<String>) -> Bool {
        let path = path.lowercased()
        if path.contains("/antigravity.app/contents/") || path.contains("/antigravity ide.app/contents/")
            || path.contains("/.gemini/antigravity-ide/") || path.contains("/.gemini/antigravity/") { return true }

        // A workspace or file called "antigravity" passed to a generic language server is unrelated.
        for index in args.indices {
            let pair = args[index].split(separator: "=", maxSplits: 1)
            guard pair.first == "--override_ide_name" || pair.first == "--app_data_dir" else { continue }
            let value = pair.count == 2 ? String(pair[1]) : args[(index + 1)...].first ?? ""
            if ["antigravity", "antigravity-ide"].contains(value.lowercased()) { return true }
        }
        return false
    }

    // MARK: Interpreter invocation

    private func interpreter(_ binary: String) -> String? {
        if binary == "nodejs" { return "node" }
        for runtime in ["node", "python", "bun", "deno", "ruby"] where binary.hasPrefix(runtime) {
            let version = binary.dropFirst(runtime.count)
            if version.isEmpty || (version.first?.isNumber == true && version.allSatisfy({ $0.isNumber || $0 == "." })) {
                return runtime
            }
        }
        return nil
    }

    private static let optionWithValue: Set<String> = [
        "-r", "--require", "--import", "--loader", "--experimental-loader", "-C", "--conditions",
        "--env-file", "--env-file-if-exists", "--title", "--inspect-port", "--redirect-warnings",
        "-W", "-X", "--check-hash-based-pycs", "-I", "--config", "--preload", "--cwd",
    ]

    private static let nonScriptOptions: Set<String> = [
        "-", "-e", "--eval", "-p", "--print", "-c", "--check", "--test", "--run", "--help", "--version",
    ]

    /// Stop at the entry point. Later arguments might be prompts, paths or names supplied to another program.
    private func script(_ runtime: String, _ arguments: ArraySlice<String>) -> Match? {
        var args = arguments
        if runtime == "deno" {
            guard args.popFirst() == "run" else { return nil }
        } else if runtime == "bun", args.first == "run" {
            args = args.dropFirst()
        }
        while let option = args.first, option.hasPrefix("-") {
            args = args.dropFirst()
            if option == "--" { break }
            if runtime == "python", option.hasPrefix("-m") {
                let module = option == "-m" ? args.popFirst() : String(option.dropFirst(2))
                guard let module, let name = enabled(module == "aider.main" ? "aider" : module) else { return nil }
                return classify(name, args)
            }
            if Self.nonScriptOptions.contains(option) || option.hasPrefix("--eval=") || option.hasPrefix("--print=")
                || option.hasPrefix("-e") || option.hasPrefix("-p") || (runtime == "python" && option.hasPrefix("-c")) { return nil }
            if Self.optionWithValue.contains(option), !(runtime == "python" && option == "-I") {
                args = args.dropFirst()
            }
        }
        guard let script = args.popFirst() else { return nil }
        var name = baseName(script)
        if let dot = name.lastIndex(of: "."), ["js", "mjs", "cjs", "ts", "py", "rb"].contains(name[name.index(after: dot)...]) {
            name = String(name[..<dot])
        }
        if let agent = enabled(name) { return classify(agent, args) }

        // Match package entry points precisely. Tests and other scripts in the same package aren't agents.
        for (path, agent) in [
            ("/@anthropic-ai/claude-code/cli.js", "claude"),
            ("/gemini-cli/dist/index.js", "gemini"),
            ("/@qwen-code/qwen-code/dist/index.js", "qwen"),
        ] where script.hasSuffix(path) && names.contains(agent) {
            return classify(agent, args)
        }
        return nil
    }

    // MARK: Agent invocation

    private static let utilityCommands: [String: Set<String>] = [
        "codex": [
            "agents", "app", "archive", "completion", "debug", "delete", "doctor", "exec-server",
            "features", "login", "logout", "mcp", "mcp-server", "migrate-nfs-db", "migrate-rollouts",
            "plugin", "queue", "remote-control", "sandbox", "unarchive", "update",
        ],
        "claude": [
            "agents", "auth", "auto-mode", "doctor", "gateway", "import", "install", "kill", "logs",
            "mcp", "plugin", "plugins", "purge", "respawn", "rm", "setup-token", "stop", "update", "upgrade",
        ],
        "agy": [
            "agent", "agents", "changelog", "conversations", "install", "login", "logout", "mcp",
            "mic-serve", "models", "plugin", "plugins", "remote-control", "update", "usage",
        ],
        "opencode": ["auth", "completion", "debug", "export", "import", "mcp", "models", "session", "stats", "uninstall", "upgrade"],
        "gemini": ["extensions", "hooks", "mcp", "skills"],
        // The unrelated SQL migration CLI shares this executable name.
        "goose": [
            "create", "down", "down-to", "fix", "redo", "reset", "status", "up", "up-by-one", "up-to", "version",
            "mysql", "postgres", "sqlite3", "mssql", "clickhouse",
        ],
    ]

    private static let globalValues: Set<String> = [
        "--config", "--enable", "--disable", "-m", "--model", "--profile", "--cd", "-C", "--add-dir",
        "--output-format", "--input-format", "--agent", "--settings", "--effort", "--remote",
    ]

    private static let agyValues: Set<String> = [
        "--conversation", "--hub-port", "--json-schema", "--log-file", "--mode",
        "--print-timeout", "--project", "--resume", "-r",
    ]

    private func classify(_ name: String, _ arguments: ArraySlice<String>, server: Bool = false) -> Match? {
        var args = arguments
        var service = server
        var prompt = false
        // Find the command after global flags, e.g. codex -c key=value --enable feature app-server.
        while let flag = args.first, flag.hasPrefix("-") {
            args = args.dropFirst()
            if flag == "--" { return (name, service) }
            if ["-h", "--help", "-V", "--version", "--type=renderer", "--type=utility", "--type=gpu-process"].contains(flag) { return nil }
            if name == "claude" && ["-v", "--claude-in-chrome-mcp", "--chrome-native-host", "--computer-use-mcp"].contains(flag) { return nil }
            if ["claude", "agy", "gemini"].contains(name) && ["-p", "--print", "--prompt"].contains(flag) { prompt = true }
            if name == "agy" && ["-i", "--prompt-interactive"].contains(flag) { prompt = true }
            if flag == "--acp" || (name == "agy" && flag == "--hub") { service = true }
            if Self.globalValues.contains(flag) || (name == "codex" && ["-c", "-p", "-s", "-a"].contains(flag))
                || (name == "agy" && Self.agyValues.contains(flag)) {
                args = args.dropFirst()
            }
        }
        guard !prompt, let command = args.popFirst() else { return (name, service) }
        if command == "help" || Self.utilityCommands[name]?.contains(command) == true { return nil }
        switch (name, command) {
        case ("codex", "app-server"):
            if let subcommand = args.first, [
                "proxy", "generate-ts", "generate-json-schema", "help", "--help", "--print-startup-config",
                "--startup-oauth", "--startup-sign-out",
            ].contains(subcommand) {
                return nil
            }
            service = true
        case ("agy", "server"):
            guard args.first == "run" else { return nil }
            service = true
        case ("agy", "acp"), ("agy", "agentview"), ("opencode", "serve"), ("opencode", "web"), ("opencode", "acp"),
             ("claude", "remote-control"):
            service = true
        default:
            break
        }
        return (name, service)
    }
}
