import LetItCookCore
import SwiftUI

struct MenuView: View {
    let controller: Controller
    let openSettings: () -> Void
    private static let durations: [(label: String, seconds: TimeInterval?)] = [
        ("Until turned off", nil), ("1 hour", 3600), ("2 hours", 7200), ("4 hours", 14400), ("8 hours", 28800)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 15) {
                header
                modes
                if controller.mode == .on { duration }
                if controller.mode == .auto { activity }
                notice
            }
            .padding(18)
            Divider()
            footer.padding(.horizontal, 15).padding(.vertical, 10)
        }
        .frame(width: 350)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var header: some View {
        let status = controller.status
        let color: Color = switch status.style {
        case .normal: .indigo
        case .monitoring: .orange
        case .awake: .init(red: 0.96, green: 0.31, blue: 0.10)
        case .warning: .orange
        case .checking: .secondary
        }
        return HStack(alignment: .center, spacing: 12) {
            Image(systemName: status.style == .normal ? "moon.zzz.fill" : status.barIcon)
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(color)
                .frame(width: 44, height: 44)
                .background(color.opacity(0.13), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(status.title).font(.system(size: 17, weight: .semibold))
                Text(status.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var modes: some View {
        HStack(spacing: 3) {
            modeButton(.off, "Off", "moon", "Allow normal sleep")
            modeButton(.auto, "Auto", "waveform.path.ecg", "Stay awake while agents work")
            modeButton(.on, "On", "flame", "Stay awake even with the lid closed")
        }
        .padding(3)
        .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 12))
        .disabled(controller.working)
    }

    private func modeButton(_ mode: Mode, _ title: String, _ symbol: String, _ hint: String) -> some View {
        let selected = controller.mode == mode
        return Button {
            if !selected { controller.setMode(mode) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).accessibilityHidden(true)
                Text(title)
            }
            .font(.system(size: 13, weight: selected ? .semibold : .medium))
            .frame(maxWidth: .infinity, minHeight: 31)
            .contentShape(Rectangle())
        }
        .buttonStyle(ModeButtonStyle(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(hint)
        .help(hint)
    }

    private var duration: some View {
        HStack {
            Label("Stay awake for", systemImage: "timer")
                .foregroundStyle(.secondary)
            Spacer()
            Picker("Stay awake for", selection: Binding(
                get: { controller.onDuration },
                set: { controller.setMode(.on, for: $0) }
            )) {
                ForEach(Self.durations, id: \.label) { item in
                    Text(item.label).tag(item.seconds)
                }
            }
            .labelsHidden()
            .fixedSize()
            .disabled(controller.working)
        }
    }

    private var activeNames: [String] {
        let active = controller.detection.activity.signals
        let agents = controller.detection.report.agents.filter { active[$0.pid] != nil }
        return Dictionary(grouping: agents, by: \.name).keys.sorted()
    }

    @ViewBuilder private var activity: some View {
        let names = activeNames
        if !names.isEmpty {
            VStack(spacing: 9) {
                ForEach(names.prefix(3), id: \.self) { name in
                    let agents = controller.detection.report.agents.filter { $0.name == name }
                    let signals = agents.compactMap { controller.detection.activity.signals[$0.pid] }
                    HStack(spacing: 7) {
                        Circle().fill(.green).frame(width: 7, height: 7)
                        Text(Self.displayName(name)).lineLimit(1).fontWeight(.medium)
                        Spacer(minLength: 4)
                        Text(signals.count > 1 ? "\(signals.count) working" : signals.first?.rawValue ?? "")
                            .foregroundStyle(.secondary).fixedSize()
                    }
                }
                if names.count > 3 { Text("And \(names.count - 3) more").foregroundStyle(.secondary) }
            }
            .font(.callout)
            .padding(.horizontal, 4)
        }
    }

    private static func displayName(_ name: String) -> String {
        switch name {
        case "claude": "Claude Code"
        case "codex": "Codex"
        case "antigravity": "Antigravity"
        case "agy": "Antigravity CLI"
        case "gemini": "Gemini CLI"
        case "opencode": "OpenCode"
        case "cursor-agent": "Cursor"
        default: name
        }
    }

    @ViewBuilder private var notice: some View {
        if controller.working {
            HStack {
                ProgressView().controlSize(.small)
                Text("Updating settings…").foregroundStyle(.secondary)
            }
        } else if controller.externallyDisabled || controller.restoreFailed {
            Button("Restore Sleep") { controller.restoreSleepNow() }
        } else if !controller.passwordlessReady {
            HStack(spacing: 12) {
                Text("On and Auto need one-time administrator approval.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Set Up…") { controller.installPasswordlessRule() }
            }
        }
        if let message = controller.powerError ?? controller.settingsError {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.secondary)
                .lineLimit(3).help(message)
                .fixedSize(horizontal: false, vertical: true)
        }
        if controller.sleepDisabled == true && !controller.externallyDisabled {
            if controller.externalDisplayConnected && controller.lockOnLidClose {
                safetyNote("Lid lock paused for an external display.")
            } else if !controller.lockOnLidClose || !controller.screenLockAvailable {
                safetyNote("Let It Cook won’t lock the screen on close.")
            }
        }
    }

    private func safetyNote(_ text: String) -> some View {
        Label(text, systemImage: "lock.open").font(.callout).foregroundStyle(.secondary)
    }

    private var footer: some View {
        HStack(spacing: 9) {
            Button(action: openSettings) {
                Label("Settings…", systemImage: "gearshape")
            }
            .keyboardShortcut(",")
            .buttonStyle(.borderless)
            .foregroundStyle(.primary)
            Spacer()
            if let battery = controller.battery {
                let level = Int((Double(battery.percent) / 25).rounded()) * 25
                Image(systemName: battery.isCharging ? "battery.100percent.bolt" : "battery.\(level)percent")
                    .accessibilityHidden(true)
                Text("\(battery.percent)%").monospacedDigit().padding(.leading, -5)
                    .help(battery.onBattery ? "On battery" : "Connected to power")
            }
            Divider().frame(height: 13).padding(.horizontal, 2)
            Button { (NSApp.delegate as? AppDelegate)?.requestQuit() } label: {
                Image(systemName: "power").font(.system(size: 13, weight: .medium))
                    .frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("q")
            .accessibilityLabel("Quit Let It Cook")
            .help("Quit Let It Cook (⌘Q)")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

private struct ModeButtonStyle: ButtonStyle {
    let selected: Bool
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(selected ? .primary : .secondary)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 9)
                        .fill(scheme == .dark ? Color(white: 0.34) : .white)
                        .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                } else if configuration.isPressed {
                    RoundedRectangle(cornerRadius: 9).fill(.primary.opacity(0.08))
                }
            }
    }
}
