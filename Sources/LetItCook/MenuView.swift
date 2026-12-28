import LetItCookCore
import SwiftUI

struct MenuView: View {
    let controller: Controller
    let openSettings: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    static let size = CGSize(width: 332, height: 205 + ModePicker.height)

    private enum Row: Equatable {
        case working, restore, setup, error, shortcuts, duration, monitoring, activity, grace
    }

    static let timerMinutes = [15, 30, 60, 120, 240, 480]

    var body: some View {
        let row = detailRow(controller.status)
        VStack(spacing: 0) {
            SleepHeader(controller: controller)
            ModePicker(selection: controller.mode) { controller.setMode($0) }
                .disabled(controller.working)
            detail(row)
                .font(.callout)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .padding(.horizontal, 3)
                .transaction { $0.animation = nil }
            Divider().overlay(.white.opacity(0.08))
            footer.padding(.horizontal, -7)
                .frame(maxHeight: .infinity)
                .padding(.bottom, 4)
        }
        .padding(.horizontal, 13)
        .frame(width: Self.size.width, height: Self.size.height)
        .background { BlackGlass() }
        .clipShape(Self.shape)
        .overlay {
            let edge: [Color] = contrast == .increased ? [.white.opacity(0.65)] :
                [.white.opacity(0.16), .white.opacity(0.07), .white.opacity(0.25)]
            Self.shape.strokeBorder(.linearGradient(colors: edge, startPoint: .top, endPoint: .bottom),
                                    lineWidth: contrast == .increased ? 1 : 0.5)
                .allowsHitTesting(false)
        }
        .environment(\.colorScheme, .dark)
    }

    private static let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

    private func detailRow(_ status: Status) -> Row {
        if controller.working { return .working }
        if controller.externallyDisabled || controller.restoreFailed { return .restore }
        if !controller.passwordlessReady { return .setup }
        if controller.powerError != nil { return .error }
        switch controller.mode {
        case .off: return .shortcuts
        case .on: return .duration
        case .auto:
            switch status.style {
            case .grace: return .grace
            case .awake, .checking: return controller.menuAgents.isEmpty ? .monitoring : .activity
            default: return .monitoring
            }
        }
    }

    @ViewBuilder private func detail(_ row: Row) -> some View {
        switch row {
        case .shortcuts: timerOptions(manual: false)
        case .duration: timerOptions(manual: true)
        case .monitoring: monitoring
        case .activity: activity(controller.menuAgents)
        case .grace:
            if case .agentsGrace(let until) = controller.decision.reason { delay(until) }
        case .working:
            HStack {
                ProgressView().controlSize(.small)
                Text("Updating settings…").foregroundStyle(.secondary)
            }
        case .restore:
            HStack {
                notice("Return control to macOS.")
                Spacer(minLength: 4)
                Button("Restore Sleep") { controller.restoreSleepNow() }
                    .help("Clear the sleep override for this Mac")
            }
        case .setup:
            HStack {
                notice("Allow sleep control to use Auto and On.")
                Spacer(minLength: 4)
                Button("Set Up…") { controller.installPasswordlessRule() }
            }
        case .error:
            HStack {
                if controller.sleepDisabled == nil {
                    Text("Retrying automatically").foregroundStyle(.secondary)
                } else {
                    notice("Couldn’t change sleep settings.")
                }
                Spacer(minLength: 0)
                Button("Retry Now") { controller.requestTick() }
            }
        }
    }

    private func notice(_ fallback: String) -> some View {
        let message = controller.powerError ?? fallback
        return Text(message).foregroundStyle(.secondary)
            .lineLimit(2).help(message).accessibilityLabel(message)
    }

    private func timerOptions(manual: Bool) -> some View {
        let options = Self.timerMinutes.prefix(manual ? 6 : 4)
        return HStack(spacing: manual ? 4 : 5) {
            if manual, let until = controller.onUntil {
                Text(timerInterval: min(Date(), until)...until, countsDown: true)
                    .monospacedDigit().fontWeight(.medium)
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .accessibilityHint("Time remaining")
                Button { controller.setMode(.on) } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 27)
                        .contentShape(Rectangle())
                }
                .buttonStyle(TimerButtonStyle())
                .accessibilityLabel("Remove timer and stay on")
                .help("Remove timer and stay on")
            } else {
                Text(manual ? "Set timer" : "Stay awake for")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            ForEach(options, id: \.self) { minutes in
                let seconds = TimeInterval(minutes * 60)
                let selected = controller.onUntil != nil && controller.onDuration == seconds
                let label = minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h"
                let duration = Duration.seconds(minutes * 60)
                let hint = (selected ? "Restart timer for " : "Stay awake for ")
                    + duration.formatted(.units(allowed: [.hours, .minutes], width: .wide))
                Button { controller.setMode(.on, for: seconds) } label: {
                    Text(label).fontWeight(.medium)
                        .frame(width: manual ? 34 : 44, height: 27)
                        .background(selected ? Color.orange.opacity(0.22) : Color.primary.opacity(0.055),
                                    in: Capsule(style: .circular))
                        .contentShape(Rectangle())
                }
                .buttonStyle(TimerButtonStyle())
                .accessibilityLabel(hint)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(hint)
            }
        }
    }

    private func delay(_ until: Date) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "timer").foregroundStyle(.orange)
            Text("Sleep in")
            Text(timerInterval: min(Date(), until)...until, countsDown: true)
                .monospacedDigit().fontWeight(.medium)
            Spacer(minLength: 4)
            Button("End delay") { controller.endGrace() }
                .help("Allow sleep now and keep watching for work")
        }
    }

    private var monitoring: some View {
        let count = AgentMatcher.parseList(controller.agentNamesText).count
        let minutes = controller.idleGraceMinutes
        return HStack(spacing: 7) {
            Image(systemName: "terminal")
            Text(count == 1 ? "1 agent selected" : "\(count) agents selected")
            Spacer()
            Text(minutes == 0 ? "No delay" : "\(minutes) min delay")
                .help("How long to stay awake after work stops")
        }
        .foregroundStyle(.secondary)
    }

    private func activity(_ agents: [WorkingAgent]) -> some View {
        let names = agents.map { WorkingAgent.displayName($0.id) }
        let details = zip(names, agents).map { name, agent in
            "\(name) · \(agent.count > 1 ? "\(agent.count) working" : agent.signal.rawValue)"
        }
        return HStack(spacing: 8) {
            Circle().fill(.green).frame(width: 7, height: 7)
                .overlay(Circle().stroke(.green.opacity(0.15), lineWidth: 4))
            Text(names.prefix(2).joined(separator: ", ")).fontWeight(.medium).lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            if names.count > 2 {
                Text("+\(names.count - 2) more").foregroundStyle(.secondary)
            } else if names.count == 1, let agent = agents.first {
                Text(agent.count > 1 ? "\(agent.count) working" : agent.signal.rawValue)
                    .foregroundStyle(.secondary).fixedSize()
            }
        }
        .help(details.joined(separator: "\n"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(details.joined(separator: ", "))
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Button(action: openSettings) {
                HStack {
                    Group {
                        if controller.settingsError != nil {
                            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                        } else {
                            Image(systemName: "gearshape").foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 16)
                    Text("Settings…")
                    Spacer()
                    Text("⌘,").foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }
            .keyboardShortcut(",")
            .help(controller.settingsError ?? "Settings (⌘,)")
            Button { (NSApp.delegate as? AppDelegate)?.requestQuit() } label: {
                HStack {
                    Image(systemName: "power").frame(width: 16).foregroundStyle(.secondary)
                    Text("Quit Let It Cook")
                    Spacer()
                    Text("⌘Q").foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }
            .keyboardShortcut("q")
        }
        .buttonStyle(CommandStyle())
    }
}

private struct CommandStyle: ButtonStyle {
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body)
            .padding(.horizontal, 9)
            .frame(height: 31)
            .contentShape(Rectangle())
            .background(.primary.opacity(configuration.isPressed ? 0.14 : hovered ? 0.08 : 0),
                        in: RoundedRectangle(cornerRadius: 7))
            .onHover { hovered = $0 }
            .onDisappear { hovered = false }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: hovered)
    }
}

private struct TimerButtonStyle: ButtonStyle {
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.primary.opacity(configuration.isPressed ? 0.10 : hovered ? 0.055 : 0),
                        in: Capsule(style: .circular))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
            .onHover { hovered = $0 }
    }
}
