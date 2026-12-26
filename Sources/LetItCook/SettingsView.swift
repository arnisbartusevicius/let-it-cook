import LetItCookCore
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Bindable var controller: Controller

    var body: some View {
        Form {
            Section("General") {
                Toggle("Launch at login", isOn: Binding(
                    get: { [.enabled, .requiresApproval].contains(controller.loginItemStatus) },
                    set: controller.setLaunchAtLogin
                ))
                if controller.loginItemStatus == .requiresApproval {
                    Button("Approve in Login Items…") { LoginItem.openSettings() }
                }
                Toggle("Restore sleep when quitting", isOn: $controller.restoreOnQuit)
                if !controller.restoreOnQuit {
                    note("Sleep may stay disabled after you quit, even after a restart.")
                }
            }
            Section("Auto mode") {
                HStack {
                    Text("Stay awake after work ends")
                    Spacer()
                    Text(controller.idleGraceMinutes == 0 ? "Off" : "\(controller.idleGraceMinutes) min")
                        .monospacedDigit().foregroundStyle(.secondary)
                    Stepper("Extra minutes", value: $controller.idleGraceMinutes, in: 0...120).labelsHidden()
                }
                Toggle(isOn: Binding(get: { controller.claudeHooksInstalled }, set: controller.setClaudeHooks)) {
                    Text("Use Claude Code hooks")
                    Text("Track prompts, tools and replies. This updates Claude’s settings and keeps a backup.")
                }
                DisclosureGroup("Agent process names", isExpanded: $controller.editingAgents) {
                    VStack(alignment: .leading, spacing: 8) {
                        TextEditor(text: $controller.agentNamesDraft)
                            .font(.system(.callout, design: .monospaced))
                            .frame(height: 52)
                            .padding(5)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                            .accessibilityLabel("Agent process names")
                        HStack {
                            Text("Separate names with commas.").font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            Button("Reset") {
                                controller.agentNamesDraft = AgentMatcher.defaultNames.joined(separator: ", ")
                                controller.commitAgentNames()
                            }
                            .disabled(controller.agentNamesDraft == AgentMatcher.defaultNames.joined(separator: ", "))
                            Button("Apply") { controller.commitAgentNames() }
                                .disabled(controller.agentNamesDraft == controller.agentNamesText)
                        }
                        .controlSize(.small)
                    }
                }
            }
            Section("Safety") {
                Toggle("Pause on low battery", isOn: $controller.batteryGuard)
                if controller.batteryGuard {
                    HStack {
                        Text("Battery level")
                        Spacer()
                        Text("\(controller.batteryThreshold)% or lower").monospacedDigit().foregroundStyle(.secondary)
                        Stepper("Battery level", value: $controller.batteryThreshold, in: 5...80, step: 5).labelsHidden()
                    }
                }
                Toggle(isOn: $controller.lockOnLidClose) {
                    Text("Lock the screen when the lid closes")
                    Text("Applies while staying awake without an external display.")
                }
                if controller.lockOnLidClose && !controller.screenLockAvailable {
                    note("Lid lock is unavailable. Set Require password to Immediately in System Settings.")
                }
            }
            Section("Sleep control") {
                HStack {
                    Label(controller.passwordlessReady ? "Automatic switching enabled" : "Administrator approval needed",
                          systemImage: controller.passwordlessReady ? "checkmark.shield" : "lock")
                    Spacer()
                    if controller.passwordlessReady {
                        Button("Remove…") { controller.removePasswordlessRule() }
                    } else {
                        Button("Set Up…") { controller.installPasswordlessRule() }
                    }
                }
                if let error = controller.settingsError ?? controller.powerError { note(error) }
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .disabled(controller.working)
        .frame(width: 480, height: min(626, (NSScreen.main?.visibleFrame.height ?? 700) - 70))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            controller.refreshSettings()
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
