import LetItCookCore
import ServiceManagement
import SwiftUI

final class SettingsWindow: NSWindow {
    init(controller: Controller) {
        let height = min(464, max(300, (NSScreen.main?.visibleFrame.height ?? 700) - 80))
        let rect = NSRect(x: 0, y: 0, width: 596, height: height)
        super.init(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        title = "Let It Cook Settings"
        isReleasedWhenClosed = false
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isMovableByWindowBackground = true
        isOpaque = false
        backgroundColor = .clear
        appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingController(rootView: SettingsView(controller: controller))
        host.sizingOptions = []
        host.safeAreaRegions = []
        contentViewController = host
        setContentSize(rect.size)
        center()
    }

    func present() {
        if isVisible || isMiniaturized {
            if isMiniaturized { deminiaturize(nil) }
            makeKeyAndOrderFront(nil)
            return
        }

        // Fade the title bar, shadow and content together without resizing the live view.
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        contentView?.layoutSubtreeIfNeeded()
        animationBehavior = .none
        alphaValue = animate ? 0 : 1
        makeKeyAndOrderFront(nil)
        animationBehavior = .default
        if animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.24
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.08, 0.18, 1)
                animator().alphaValue = 1
            }
        }
    }
}

struct SettingsView: View {
    @Bindable var controller: Controller
    @State var pane = Pane.general
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Pane: String, CaseIterable {
        case general = "General"
        case auto = "Auto Mode"
        case safety = "Battery & Lock"

        var symbol: String {
            switch self {
            case .general: "gearshape.fill"
            case .auto: "sparkles"
            case .safety: "bolt.fill"
            }
        }

        var color: Color {
            switch self {
            case .general: .gray
            case .auto: Mode.auto.tint
            case .safety: .green
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 178)
            Divider().overlay(.white.opacity(0.06))
            VStack(spacing: 0) {
                page(pane).id(pane)

                if let error = controller.settingsError ?? controller.powerError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .textSelection(.enabled)
                        .lineLimit(3)
                        .help(error)
                        .padding([.horizontal, .bottom], 16)
                }
            }
        }
        .background { BlackGlass().ignoresSafeArea() }
        .tint(Mode.auto.tint)
        .environment(\.colorScheme, .dark)
        .disabled(controller.working)
        .onChange(of: pane) { controller.commitAgentNames() }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Pane.allCases, id: \.self) { item in
                Button { pane = item } label: {
                    HStack(spacing: 9) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(item == pane ? (item == .general ? .white : item.color) : .secondary)
                            .frame(width: 22)
                            .accessibilityHidden(true)
                        Text(item.rawValue).fontWeight(.medium)
                    }
                    .padding(.horizontal, 9)
                    .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SidebarStyle(selected: pane == item))
                .background {
                    if pane == item {
                        GlassSelection(shape: RoundedRectangle(cornerRadius: 13), interactive: false)
                            .matchedGeometryEffect(id: "selection", in: selection)
                            .transition(.identity)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityAddTraits(pane == item ? .isSelected : [])
            }
            Spacer()
            HStack(spacing: 7) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 33, height: 33).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Let It Cook").fontWeight(.semibold)
                    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                        Text("Version \(version)").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.leading, 4)
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.04), value: pane)
        .padding(.horizontal, 10).padding(.top, 51).padding(.bottom, 15)
    }

    private func badge(_ item: Pane) -> some View {
        Image(systemName: item.symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(item.color.gradient, in: RoundedRectangle(cornerRadius: 6))
            .accessibilityHidden(true)
    }

    private func page(_ pane: Pane) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                badge(pane)
                Text(pane.rawValue).font(.system(size: 16, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            .frame(height: 51)
            .padding(.horizontal, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch pane {
                    case .general: general
                    case .auto: automation
                    case .safety: safety
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
    }

    private var general: some View {
        Group {
            SettingsGroup {
                SleepHeader(controller: controller)
                    .padding(.horizontal, 12)
                ModePicker(selection: controller.mode) { controller.setMode($0) }
                    .padding(.horizontal, 10).padding(.bottom, 10)
            }
            SettingsGroup {
                SettingSwitch("Launch at login", isOn: Binding(
                    get: { [.enabled, .requiresApproval].contains(controller.loginItemStatus) },
                    set: controller.setLaunchAtLogin
                ))
                if controller.loginItemStatus == .requiresApproval {
                    Button("Approve in Login Items…") { LoginItem.openSettings() }.settingRow()
                }
                Divider()
                SettingSwitch("Restore sleep when quitting", isOn: $controller.restoreOnQuit,
                              detail: controller.restoreOnQuit ? nil : "Sleep may stay disabled even after a restart.")
            }

            SettingsGroup("Sleep Control") {
                HStack(spacing: 10) {
                    let ready = controller.passwordlessReady
                    Image(systemName: ready ? "checkmark.circle.fill" : "lock.fill")
                        .foregroundStyle(ready ? Color.green : .orange).accessibilityHidden(true)
                    Text(ready ? "Permission granted" : "Approval needed")
                        .fontWeight(.medium)
                    Spacer()
                    if ready {
                        Button("Remove…") { controller.removePasswordlessRule() }
                    } else {
                        Button("Set Up…") { controller.installPasswordlessRule() }
                    }
                }
                .settingRow()
            }
            Text(controller.passwordlessReady
                ? "Let It Cook can manage sleep without asking each time."
                : "Auto and On need one-time administrator approval.")
                .font(.callout).foregroundStyle(.secondary)
                .padding(.horizontal, 7).padding(.top, -11)
        }
    }

    private var safety: some View {
        Group {
            SettingsGroup("Battery") {
                SettingSwitch("Pause on low battery", isOn: $controller.batteryGuard)
                if controller.batteryGuard {
                    Divider()
                    ThresholdSlider(value: $controller.batteryThreshold).settingRow()
                }
            }
            Text(controller.batteryGuard
                ? "Your Mac can sleep at or below this level. Plug in to resume Auto or On."
                : "Auto and On can keep your Mac awake even when the battery is low.")
                .font(.callout).foregroundStyle(.secondary)
                .padding(.horizontal, 7).padding(.top, -11)
            SettingsGroup("Screen Lock") {
                SettingSwitch("Lock the screen when the lid closes", isOn: $controller.lockOnLidClose)
                    .disabled(!controller.screenLockAvailable)
            }
            Text(controller.screenLockAvailable
                ? "Only while Let It Cook is keeping your Mac awake and no external display is connected."
                : "Screen locking is unavailable on this Mac.")
                .font(.callout).foregroundStyle(.secondary)
                .padding(.horizontal, 7).padding(.top, -11)
        }
    }

    private var automation: some View {
        Group {
            SettingsGroup {
                HStack {
                    Text("Allow sleep after work stops")
                    Spacer()
                    Text(delayLabel).foregroundStyle(.secondary).monospacedDigit()
                    Stepper("Delay before sleep", value: $controller.idleGraceMinutes, in: 0...120)
                        .labelsHidden()
                        .accessibilityValue(delayLabel)
                }
                .settingRow()
                Divider()
                SettingSwitch("Use Claude Code hooks",
                              isOn: Binding(get: { controller.claudeHooksInstalled }, set: controller.setClaudeHooks),
                              detail: "Backs up and updates Claude’s settings.")
            }

            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("Agents to Watch").fontWeight(.medium).foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset") {
                        controller.agentNamesDraft = AgentMatcher.defaultNames.joined(separator: ", ")
                        controller.commitAgentNames()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(controller.watchesDefaultAgents ? .secondary : Mode.auto.tint)
                    .disabled(controller.watchesDefaultAgents)
                }
                .padding(.horizontal, 7)
                SettingsGroup {
                    AgentChoices(controller: controller).settingRow()
                }
            }
        }
    }

    private var delayLabel: String {
        controller.idleGraceMinutes == 0 ? "Immediately" : "\(controller.idleGraceMinutes) min"
    }
}

private struct SettingSwitch: View {
    let title: String
    let isOn: Binding<Bool>
    let detail: String?

    init(_ title: String, isOn: Binding<Bool>, detail: String? = nil) {
        self.title = title
        self.isOn = isOn
        self.detail = detail
    }

    var body: some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .accessibilityLabel(title)
        .accessibilityHint(detail ?? "")
        .settingRow()
    }
}

private struct ThresholdSlider: View {
    @Binding var value: Int
    @State private var preview: Int?

    var body: some View {
        let level = preview ?? value
        VStack(spacing: 6) {
            HStack {
                Text("Pause at or below")
                Spacer()
                Text("\(level)%")
                    .monospacedDigit()
                    .padding(.horizontal, 8).frame(height: 22)
                    .background(.primary.opacity(0.06), in: Capsule())
            }
            Slider(value: Binding(
                get: { Double(level) },
                set: { new in
                    if preview != nil { preview = Int(new) } else { value = Int(new) }
                }
            ), in: 5...80, step: 5, onEditingChanged: { editing in
                if editing { preview = value }
                else if let preview {
                    if value != preview { value = preview }
                    self.preview = nil
                }
            })
            .accessibilityLabel("Low battery threshold")
            .accessibilityValue("\(level) percent")
        }
    }
}

private struct SidebarStyle: ButtonStyle {
    let selected: Bool
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.white.opacity(configuration.isPressed ? 0.13 : hovered && !selected ? 0.065 : 0),
                        in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .onHover { hovered = $0 }
            .onDisappear { hovered = false }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: hovered)
    }
}

private struct SettingsGroup<Content: View>: View {
    let title: String?
    let content: Content
    @Environment(\.colorSchemeContrast) private var contrast

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                Text(title).fontWeight(.medium).foregroundStyle(.secondary)
                    .padding(.leading, 7).accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) { content }
                .background(.white.opacity(0.06), in: shape)
                .overlay(shape.strokeBorder(.white.opacity(contrast == .increased ? 0.45 : 0.12),
                                            lineWidth: contrast == .increased ? 1 : 0.5)
                    .allowsHitTesting(false))
        }
    }
}

private extension View {
    func settingRow() -> some View {
        padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
    }
}

private struct AgentChoices: View {
    let controller: Controller
    @State private var additional = ""
    @FocusState private var editing: Bool

    private static let choices = AgentMatcher.defaultNames.sorted {
        WorkingAgent.displayName($0).localizedStandardCompare(WorkingAgent.displayName($1)) == .orderedAscending
    }
    private var names: [String] { AgentMatcher.parseList(controller.agentNamesText) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: [.init(.flexible(), alignment: .leading), .init(.flexible(), alignment: .leading)], spacing: 9) {
                ForEach(Self.choices, id: \.self) { name in
                    Toggle(name == "agy" ? "Antigravity CLI (agy)" : WorkingAgent.displayName(name), isOn: selected(name))
                        .toggleStyle(.checkbox)
                        .help(name)
                }
            }
            Divider()
            TextField("Other process names", text: Binding(
                get: { additional },
                set: { draft in
                    additional = draft
                    let enabled = names.filter(AgentMatcher.defaultNames.contains)
                    controller.agentNamesDraft = (enabled + [draft]).joined(separator: ", ")
                }
            ), prompt: Text("Other process names, separated by commas"))
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel("Other process names")
            .focused($editing)
            .onSubmit { editing = false }
            .onChange(of: editing) {
                if !editing {
                    controller.commitAgentNames()
                    additional = customNames
                }
            }
            if names.isEmpty {
                Text("Choose at least one agent to use Auto.").font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .onChange(of: controller.agentNamesText, initial: true) {
            additional = customNames
        }
    }

    private var customNames: String {
        names.filter { !AgentMatcher.defaultNames.contains($0) }.joined(separator: ", ")
    }

    private func selected(_ name: String) -> Binding<Bool> {
        Binding(get: { names.contains(name) }, set: { enabled in
            var updated = AgentMatcher.parseList(controller.agentNamesDraft).filter { $0 != name }
            if enabled { updated.append(name) }
            controller.agentNamesDraft = updated.joined(separator: ", ")
            controller.commitAgentNames()
        })
    }
}
