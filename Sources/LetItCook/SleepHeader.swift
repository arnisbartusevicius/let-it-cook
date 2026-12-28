import SwiftUI

struct SleepHeader: View {
    let controller: Controller
    @State private var lastStatus: Status?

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
            // Checking, warning and lid-lock changes must not move the other lines.
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(shown.title)
                    if shown.style == .warning {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                }
                .font(.system(size: 16, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(height: 19)
                Text(shown.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .frame(height: 15)
                deviceStatus.frame(height: 13).padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .transaction { $0.animation = nil }
            .accessibilityElement(children: .combine)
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
            if let lockNote {
                HStack(spacing: 5) {
                    Image(systemName: "lock.open").accessibilityHidden(true)
                    Text(lockNote)
                }
                .font(.caption).fixedSize()
                .help("Let It Cook won’t lock your screen when the lid closes.")
            }
        }
        .foregroundStyle(.secondary)
    }
}
