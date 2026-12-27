import SwiftUI

struct SleepHeader: View {
    let controller: Controller
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lastStatus: Status?
    private var fade: Animation? { reduceMotion ? nil : .easeOut(duration: 0.16) }

    var body: some View {
        let status = controller.status
        let shown = status.style == .checking ? lastStatus ?? status : status
        header(shown)
            .frame(height: 65)
            .padding(.horizontal, 4)
            .padding(.vertical, 11)
            .task(id: status) {
                // Skip the intermediate clock for power reads that finish in a few frames.
                if status.style == .checking { try? await Task.sleep(for: Status.checkDelay) }
                if !Task.isCancelled { lastStatus = status }
            }
            .onDisappear { lastStatus = nil }
    }

    private func header(_ shown: Status) -> some View {
        HStack(spacing: 15) {
            MacBadge(style: shown.style)
            VStack(alignment: .leading, spacing: 2) {
                ZStack(alignment: .leading) {
                    HStack(spacing: 5) {
                        if shown.style == .warning {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        Text(shown.title)
                    }
                    .id(shown.title)
                    .transition(reduceMotion ? .identity : .exchange)
                }
                .font(.system(size: 16, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.8)
                ZStack(alignment: .leading) {
                    Text(shown.detail)
                        .id(shown.detail)
                        .transition(reduceMotion ? .identity : .exchange)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                if controller.battery != nil || lockNote != nil {
                    deviceStatus.padding(.top, 2)
                }
            }
            .animation(fade, value: shown)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
        }
    }

    private var lockNote: String? {
        guard controller.sleepDisabled == true, !controller.externallyDisabled else { return nil }
        if !controller.lockOnLidClose { return "Lid lock off" }
        if !controller.screenLockAvailable { return "Lock unavailable" }
        if controller.externalDisplayConnected { return "Lid lock paused" }
        return nil
    }

    private var deviceStatus: some View {
        HStack(spacing: 11) {
            if let battery = controller.battery {
                let level = min(100, max(0, Int((Double(battery.percent) / 25).rounded()) * 25))
                HStack(spacing: 4) {
                    Image(systemName: battery.isCharging ? "battery.100percent.bolt" : "battery.\(level)percent")
                        .accessibilityHidden(true)
                    Text("\(battery.percent)%").monospacedDigit()
                }
                .font(.caption).fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Battery \(battery.percent) percent")
                .accessibilityValue(battery.isCharging ? "Charging" : battery.onBattery ? "On battery" : "Connected to power")
                .help(battery.onBattery ? "On battery" : "Connected to power")
            }
            ZStack {
                if let lockNote {
                    HStack(spacing: 5) {
                        Image(systemName: "lock.open").accessibilityHidden(true)
                        Text(lockNote)
                    }
                    .font(.caption).fixedSize()
                    .help("Let It Cook won’t lock your screen when the lid closes.")
                    .transition(.opacity)
                }
            }
            .animation(fade, value: lockNote)
        }
        .foregroundStyle(.secondary)
    }
}
