import LetItCookCore
import SwiftUI

// Replace outgoing text immediately. Crossfading two sets of controls
// leaves overlapping labels when a power check finishes mid-transition.
private struct Arrival: ViewModifier {
    let entering: Bool

    func body(content: Content) -> some View {
        content.opacity(entering ? 0.55 : 1).offset(y: entering ? 3 : 0)
    }
}

extension AnyTransition {
    static var exchange: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: Arrival(entering: true), identity: Arrival(entering: false)),
            removal: .identity
        )
    }
}

struct MenuView: View {
    let controller: Controller
    let openSettings: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let size = CGSize(width: 332, height: 205 + ModePicker.height)

    private enum Row: Equatable {
        case working, restore, setup, error, shortcuts, duration, monitoring, activity, grace
    }

    enum DurationChoice: Hashable {
        case indefinite, timed(TimeInterval), custom

        static let presets: [(label: String, choice: Self)] = [
            ("Until turned off", .indefinite), ("15 minutes", .timed(900)), ("30 minutes", .timed(1800)),
            ("1 hour", .timed(3600)), ("2 hours", .timed(7200)), ("4 hours", .timed(14400)), ("8 hours", .timed(28800))
        ]

        init(until: Date?, duration: TimeInterval?) {
            guard until != nil else { self = .indefinite; return }
            if let duration, Self.presets.contains(where: { $0.choice == .timed(duration) }) {
                self = .timed(duration)
            } else {
                self = .custom
            }
        }
    }

    private var fade: Animation? { reduceMotion ? nil : .easeOut(duration: 0.16) }

    var body: some View {
        let row = detailRow(controller.status)
        VStack(spacing: 0) {
            SleepHeader(controller: controller)
            ModePicker(selection: controller.mode) { controller.setMode($0) }
                .disabled(controller.working)
            ZStack {
                detail(row)
                    .id(row)
                    .transition(reduceMotion ? .identity : .exchange)
            }
            .font(.callout)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .padding(.horizontal, 3)
            .animation(fade, value: row)
            Divider()
            footer.padding(.horizontal, -7)
                .frame(maxHeight: .infinity)
                .padding(.bottom, 4)
        }
        .padding(.horizontal, 13)
        .frame(width: Self.size.width, height: Self.size.height)
    }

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
            case .awake: return .activity
            default: return .monitoring
            }
        }
    }

    @ViewBuilder private func detail(_ row: Row) -> some View {
        switch row {
        case .shortcuts: shortcuts
        case .duration: duration
        case .monitoring: monitoring
        case .activity:
            let agents = WorkingAgent.groups(in: controller.detection)
            if agents.isEmpty { monitoring } else { activity(agents) }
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

    private var shortcuts: some View {
        HStack(spacing: 5) {
            Text("Stay awake for").foregroundStyle(.secondary)
            Spacer(minLength: 0)
            ForEach([15, 30, 60, 120], id: \.self) { minutes in
                let label = minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h"
                let duration = Duration.seconds(minutes * 60)
                let hint = "Stay awake for " + duration.formatted(.units(allowed: [.hours, .minutes], width: .wide))
                Button { controller.setMode(.on, for: TimeInterval(minutes * 60)) } label: {
                    Text(label).fontWeight(.medium)
                        .frame(width: 44, height: 27)
                        .background(.primary.opacity(0.055), in: Capsule(style: .circular))
                        .contentShape(Rectangle())
                }
                .buttonStyle(TimerButtonStyle())
                .accessibilityLabel(hint)
                .help(hint)
            }
        }
    }

    private var duration: some View {
        let selected = DurationChoice(until: controller.onUntil, duration: controller.onDuration)
        return HStack(spacing: 6) {
            Image(systemName: "timer").foregroundStyle(.secondary)
            if let until = controller.onUntil {
                Text(timerInterval: min(Date(), until)...until, countsDown: true)
                    .monospacedDigit().fontWeight(.medium)
                    .accessibilityHint("Time remaining")
            } else {
                Text("Duration").foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            durationPicker(selected)
                .labelsHidden()
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .fixedSize()
                .accessibilityHint("Change how long your Mac stays awake")
        }
    }

    private func durationPicker(_ selected: DurationChoice) -> some View {
        Picker("Duration", selection: Binding(
            get: { selected },
            set: { choice in
                switch choice {
                case .indefinite: controller.setMode(.on)
                case .timed(let seconds): controller.setMode(.on, for: seconds)
                case .custom: break
                }
            }
        )) {
            ForEach(DurationChoice.presets, id: \.choice) { item in
                Text(item.label).tag(item.choice)
            }
            if selected == .custom {
                Text("Custom timer").tag(DurationChoice.custom).disabled(true)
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
                    if controller.settingsError != nil {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    } else {
                        Image(systemName: "gearshape").frame(width: 16).foregroundStyle(.secondary)
                    }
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
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
            .onHover { hovered = $0 }
    }
}
