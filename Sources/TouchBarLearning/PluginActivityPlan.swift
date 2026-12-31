import Foundation
import SystemMonitoring

/// Only effective surfaces and open windows request data. No view owns a timer.
/// One quota reader serves both quota windows. Pomodoro has its own clock.
struct PluginActivityPlan: Equatable {
    let codex: Bool
    let quota: Bool
    let tokens: Bool
    let devin: Bool
    let speed: Bool
    let metrics: [String]

    init(activeKeys: [String], mainWindow: Bool, details: Bool, sleeping: Bool) {
        let keys = sleeping ? Set<String>() : Set(activeKeys)
        codex = (!sleeping && mainWindow) || keys.contains(TouchBarPluginKey.gptStatus)
        quota = (!sleeping && (mainWindow || details))
            || keys.contains(TouchBarPluginKey.gptUsage) || keys.contains(TouchBarPluginKey.gptUsage7d)
        // Opening a panel must not opt the user into a script, an external
        // token counter, network access or continuous speed measurement.
        tokens = keys.contains(TouchBarPluginKey.todayTokens)
        devin = keys.contains(TouchBarPluginKey.devinUsage7d)
        speed = keys.contains(TouchBarPluginKey.agentSpeed)
        metrics = MetricID.allCases.map(\.rawValue).filter(keys.contains)
    }
}

enum SmartMenu {
    static func timerText(_ text: String, idle: Bool, smart: Bool) -> String {
        smart && idle ? "🍅" : text
    }

    /// A missing or stale reading must never be mistaken for a safe temperature.
    static func visibleKeys(_ keys: [String], metrics: MetricsSnapshot,
                            thresholds: [String: [Double]]) -> [String] {
        keys.filter { key in
            switch MetricID(rawValue: key) {
            case .cpuTemperature, .gpuTemperature, .batteryTemperature:
                return MetricThresholds.level(key, snapshot: metrics, overrides: thresholds) != .normal
            default:
                return true
            }
        }
    }

    static func quotaText(_ value: String, remaining: Int?, stale: Bool) -> String {
        guard !stale, let remaining, (0...20).contains(remaining) else { return value }
        return (remaining <= 10 ? "🔴" : "🟠") + value
    }
}
