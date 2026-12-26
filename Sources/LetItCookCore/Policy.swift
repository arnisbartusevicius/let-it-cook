import Foundation

public enum Mode: String, Sendable {
    case off
    case on
    case auto
}

public struct BatteryState: Equatable, Sendable {
    public var percent: Int
    public var onBattery: Bool
    public var isCharging: Bool

    public init(percent: Int, onBattery: Bool, isCharging: Bool = false) {
        self.percent = percent
        self.onBattery = onBattery
        self.isCharging = isCharging
    }
}

public enum Reason: Equatable, Sendable {
    case off
    case manual(until: Date?)
    case expired
    case agentsActive(count: Int)
    case agentsGrace(until: Date)
    case agentsIdle
    case lowBattery(percent: Int)
    case thermal
}

public struct Decision: Equatable, Sendable {
    public var keepAwake: Bool
    public var reason: Reason
    public var timerExpired: Bool

    public init(keepAwake: Bool, reason: Reason, timerExpired: Bool = false) {
        self.keepAwake = keepAwake
        self.reason = reason
        self.timerExpired = timerExpired
    }
}

public struct PolicyInput: Sendable {
    public var mode: Mode
    public var onUntil: Date?
    public var now: Date
    public var activeAgentCount: Int
    public var lastAgentActivity: Date?
    public var idleGrace: TimeInterval
    public var battery: BatteryState?
    public var batteryGuardEnabled: Bool
    public var batteryThreshold: Int
    public var thermalCritical: Bool

    public init(
        mode: Mode,
        onUntil: Date? = nil,
        now: Date,
        activeAgentCount: Int = 0,
        lastAgentActivity: Date? = nil,
        idleGrace: TimeInterval = 120,
        battery: BatteryState? = nil,
        batteryGuardEnabled: Bool = true,
        batteryThreshold: Int = 20,
        thermalCritical: Bool = false
    ) {
        self.mode = mode
        self.onUntil = onUntil
        self.now = now
        self.activeAgentCount = activeAgentCount
        self.lastAgentActivity = lastAgentActivity
        self.idleGrace = idleGrace
        self.battery = battery
        self.batteryGuardEnabled = batteryGuardEnabled
        self.batteryThreshold = batteryThreshold
        self.thermalCritical = thermalCritical
    }
}

public enum Policy {
    public static func evaluate(_ input: PolicyInput) -> Decision {
        let wanted: Decision
        switch input.mode {
        case .off:
            return Decision(keepAwake: false, reason: .off)

        case .on:
            if let until = input.onUntil, until <= input.now {
                return Decision(keepAwake: false, reason: .expired, timerExpired: true)
            }
            wanted = Decision(keepAwake: true, reason: .manual(until: input.onUntil))

        case .auto:
            if input.activeAgentCount > 0 {
                wanted = Decision(keepAwake: true, reason: .agentsActive(count: input.activeAgentCount))
            } else if let last = input.lastAgentActivity, last <= input.now, input.now < last.addingTimeInterval(input.idleGrace) {
                wanted = Decision(keepAwake: true, reason: .agentsGrace(until: last.addingTimeInterval(input.idleGrace)))
            } else {
                return Decision(keepAwake: false, reason: .agentsIdle)
            }
        }

        // Safety guards override any request to stay awake.
        if input.thermalCritical {
            return Decision(keepAwake: false, reason: .thermal)
        }
        if input.batteryGuardEnabled,
           let battery = input.battery,
           battery.onBattery,
           battery.percent <= input.batteryThreshold {
            return Decision(keepAwake: false, reason: .lowBattery(percent: battery.percent))
        }
        return wanted
    }
}
