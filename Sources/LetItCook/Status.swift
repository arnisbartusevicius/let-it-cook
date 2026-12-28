import Foundation
import LetItCookCore

struct Status: Equatable {
    static let checkDelay = Duration.milliseconds(800)
    enum Style: CaseIterable { case normal, awake, grace, monitoring, warning, checking }
    let style: Style
    let title: String
    let detail: String

    var barIcon: MenuBarIcon {
        switch style {
        case .normal: .system("moon.zzz")
        case .awake: .flame(filled: true)
        case .grace: .system("timer")
        case .monitoring: .flame(filled: false)
        case .warning: .system("exclamationmark.triangle")
        case .checking: .system("clock")
        }
    }

    static func deadline(_ date: Date, now: Date = Date()) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDate(now, inSameDayAs: date) { return time }
        if let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now),
           Calendar.current.isDate(tomorrow, inSameDayAs: date) { return "\(time) tomorrow" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}

struct WorkingAgent: Identifiable, Equatable {
    let id: String
    let count: Int
    let signal: Activity.Signal

    static func displayName(_ name: String) -> String {
        switch name {
        case "claude": "Claude Code"
        case "codex": "Codex"
        case "antigravity": "Antigravity"
        case "agy": "Antigravity CLI"
        case "gemini": "Gemini CLI"
        case "opencode": "OpenCode"
        case "cursor-agent": "Cursor"
        case "aider": "Aider"
        case "goose": "Goose"
        case "droid": "Droid"
        case "amp": "Amp"
        case "qwen": "Qwen"
        default: name
        }
    }

    static func groups(in detection: Detection) -> [Self] {
        var groups: [String: [Activity.Signal]] = [:]
        for agent in detection.report.agents {
            guard let signal = detection.activity.signals[agent.pid] else { continue }
            let name = detection.activity.signalNames[agent.pid] ?? agent.name
            groups[name, default: []].append(signal)
        }
        return groups.compactMap { name, signals -> Self? in
            guard let first = signals.first else { return nil }
            return Self(id: name, count: signals.count, signal: first)
        }.sorted { displayName($0.id).localizedStandardCompare(displayName($1.id)) == .orderedAscending }
    }
}

extension Controller {
    var status: Status {
        if restoreFailed {
            return Status(style: .warning, title: "Check sleep settings", detail: "Couldn’t confirm normal sleep.")
        }
        if modePending {
            let detail = switch mode {
            case .off: "Confirming normal sleep…"
            case .auto: "Checking for agent activity…"
            case .on: "Confirming sleep is disabled…"
            }
            return Status(style: .checking, title: "Checking sleep", detail: detail)
        }
        if externallyDisabled {
            return Status(style: .warning, title: "Sleep disabled", detail: "Another process blocks sleep.")
        }
        guard let actual = sleepDisabled else {
            return Status(style: .warning, title: "Sleep status unknown", detail: "Can’t read power settings.")
        }
        if actual != decision.keepAwake {
            if powerError != nil {
                return Status(style: .warning, title: actual ? "Sleep disabled" : "Sleep allowed",
                              detail: "Couldn’t apply this mode.")
            }
            return Status(style: .checking, title: "Updating sleep", detail: "Confirming power settings…")
        }
        let warning: (String) -> Status = { Status(style: .warning, title: "Paused", detail: $0) }
        switch decision.reason {
        case .off, .expired:
            return Status(style: .normal, title: "Sleep allowed", detail: "Closing the lid works as usual.")
        case .manual(let until):
            let limit = until.map { "Until " + Status.deadline($0) } ?? "Even with the lid closed."
            return Status(style: .awake, title: "Staying awake", detail: limit)
        case .agentsActive(let count):
            let title = count == 1 ? "One agent is working." : "\(count) agents are working."
            return Status(style: .awake, title: "Staying awake", detail: title)
        case .agentsGrace(let until):
            return Status(style: .grace, title: "Work finished", detail: "Sleep resumes at \(Status.deadline(until)).")
        case .agentsIdle:
            if AgentMatcher.parseList(agentNamesText).isEmpty { return warning("Select an agent in Settings.") }
            if detection.time != nil, detection.processCount == 0 {
                return warning("Scan failed. Sleep is allowed.")
            }
            if !passwordlessReady { return warning("Allow sleep control for Auto.") }
            return Status(style: .monitoring, title: "Waiting for work", detail: "Sleep allowed until work starts.")
        case .lowBattery(let percent):
            return warning("Battery at \(percent)%. Plug in to resume.")
        case .thermal:
            return warning("Sleep allowed while cooling.")
        }
    }
}
