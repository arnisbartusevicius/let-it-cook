import Foundation
import LetItCookCore

struct Status {
    enum Style { case normal, awake, monitoring, warning, checking }
    let style: Style
    let title: String
    let detail: String

    var barIcon: String {
        switch style {
        case .normal: "moon.zzz"
        case .awake: "flame.fill"
        case .monitoring: "flame"
        case .warning: "exclamationmark.triangle"
        case .checking: "clock"
        }
    }
}

extension Controller {
    var status: Status {
        if restoreFailed {
            return Status(style: .warning, title: "Check sleep settings", detail: "Let It Cook couldn’t confirm normal sleep.")
        }
        if externallyDisabled {
            return Status(style: .warning, title: "Sleep disabled", detail: "Another app or command is keeping your Mac awake.")
        }
        guard let actual = sleepDisabled else {
            return Status(style: .checking, title: "Checking sleep", detail: "Reading your Mac’s power settings…")
        }
        if actual != decision.keepAwake {
            if powerError != nil {
                return Status(style: .warning, title: actual ? "Sleep disabled" : "Sleep allowed",
                              detail: "Your selected mode couldn’t take effect.")
            }
            return Status(style: .checking, title: "Updating sleep", detail: "Confirming your Mac’s power settings…")
        }
        let warning: (String) -> Status = { Status(style: .warning, title: "Paused", detail: $0) }
        switch decision.reason {
        case .off, .expired:
            return Status(style: .normal, title: "Sleep allowed", detail: "Closing the lid works as usual.")
        case .manual(let until):
            let time = until.map { "until " + $0.formatted(date: .omitted, time: .shortened) } ?? "indefinitely"
            return Status(style: .awake, title: "Staying awake", detail: "The lid can stay closed \(time).")
        case .agentsActive(let count):
            let title = count == 1 ? "One agent is working." : "\(count) agents are working."
            return Status(style: .awake, title: "Staying awake", detail: title + " You can close the lid.")
        case .agentsGrace(let until):
            return Status(style: .awake, title: "Finishing up", detail: "No active agents. Sleep resumes at \(until.formatted(date: .omitted, time: .shortened)).")
        case .agentsIdle:
            if detection.time != nil, detection.processCount == 0 {
                return warning("Couldn’t scan processes. Sleep is allowed.")
            }
            if AgentMatcher.parseList(agentNamesText).isEmpty { return warning("Choose at least one agent in Settings.") }
            return Status(style: .monitoring, title: "Waiting for work", detail: "No active agents. Sleep is allowed.")
        case .lowBattery(let percent):
            return warning("Battery at \(percent)%. Plug in to resume.")
        case .thermal:
            return warning("Your Mac needs to cool down. Sleep is allowed.")
        }
    }
}
