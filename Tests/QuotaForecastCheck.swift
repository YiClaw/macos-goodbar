import Foundation

@main struct QuotaForecastCheck {
    static func main() throws {
        var passed = 0
        func check(_ condition: Bool, _ label: String) {
            precondition(condition, label)
            passed += 1
            print("PASS: \(label)")
        }

        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let oneHour = start.addingTimeInterval(3_600)
        let twoHours = start.addingTimeInterval(7_200)
        let reset = start.addingTimeInterval(5 * 3_600)

        check(
            QuotaForecastModel.consumptionRatePercentPerHour(from: [], for: .fiveHour, at: twoHours) == nil,
            "empty history has no consumption rate"
        )
        let single = [QuotaForecastSample(window: .fiveHour, remainingPercent: 80, sampledAt: start)]
        check(
            QuotaForecastModel.consumptionRatePercentPerHour(from: single, for: .fiveHour, at: twoHours) == nil,
            "one observation has no consumption rate"
        )

        let rateSamples = [
            QuotaForecastSample(window: .fiveHour, remainingPercent: 90, sampledAt: start),
            QuotaForecastSample(window: .fiveHour, remainingPercent: 70, sampledAt: twoHours),
        ]
        check(
            QuotaForecastModel.consumptionRatePercentPerHour(from: rateSamples, for: .fiveHour, at: twoHours) == 10,
            "rate is the percentage-point drop per hour"
        )

        let reversed = [rateSamples[1], rateSamples[0]]
        check(
            QuotaForecastModel.consumptionRatePercentPerHour(from: reversed, for: .fiveHour, at: twoHours) == 10,
            "out-of-order observations are sorted before calculation"
        )
        let duplicateTime = [
            QuotaForecastSample(window: .fiveHour, remainingPercent: 90, sampledAt: start),
            QuotaForecastSample(window: .fiveHour, remainingPercent: 70, sampledAt: start),
        ]
        check(
            QuotaForecastModel.consumptionRatePercentPerHour(from: duplicateTime, for: .fiveHour, at: twoHours) == nil,
            "zero elapsed time does not produce a rate"
        )

        let noUsage = [
            QuotaForecastSample(window: .fiveHour, remainingPercent: 70, sampledAt: start),
            QuotaForecastSample(window: .fiveHour, remainingPercent: 70, sampledAt: twoHours),
        ]
        check(
            QuotaForecastModel.consumptionRatePercentPerHour(from: noUsage, for: .fiveHour, at: twoHours) == 0,
            "unchanged remaining quota has zero consumption rate"
        )
        let resetCycleSamples = [
            QuotaForecastSample(window: .fiveHour, remainingPercent: 20, sampledAt: start, resetAt: reset),
            QuotaForecastSample(window: .fiveHour, remainingPercent: 100, sampledAt: oneHour, resetAt: oneHour.addingTimeInterval(5 * 3_600)),
            QuotaForecastSample(window: .fiveHour, remainingPercent: 90, sampledAt: twoHours, resetAt: oneHour.addingTimeInterval(5 * 3_600)),
        ]
        check(
            QuotaForecastModel.consumptionRatePercentPerHour(from: resetCycleSamples, for: .fiveHour, at: twoHours) == 10,
            "readings from an earlier reset cycle are excluded"
        )
        check(
            QuotaForecastModel.consumptionRatePercentPerHour(from: rateSamples, for: .sevenDay, at: twoHours) == nil,
            "samples from another quota window are excluded"
        )
        let stale = [
            QuotaForecastSample(window: .fiveHour, remainingPercent: 90, sampledAt: start),
            QuotaForecastSample(window: .fiveHour, remainingPercent: 70, sampledAt: twoHours),
        ]
        check(
            QuotaForecastModel.consumptionRatePercentPerHour(
                from: stale,
                for: .fiveHour,
                at: start.addingTimeInterval(6 * 3_600)
            ) == nil,
            "samples older than the active quota window are ignored"
        )

        check(
            QuotaForecastModel.projectedRemainingPercent(
                currentRemainingPercent: 80,
                consumptionRatePercentPerHour: 5,
                at: start,
                resetAt: reset
            ) == 55,
            "remaining quota is projected at the reset time"
        )
        check(
            QuotaForecastModel.projectedRemainingPercent(
                currentRemainingPercent: 10,
                consumptionRatePercentPerHour: 5,
                at: start,
                resetAt: reset
            ) == 0,
            "projected remaining quota is clamped at zero"
        )
        check(
            QuotaForecastModel.projectedRemainingPercent(
                currentRemainingPercent: 80,
                consumptionRatePercentPerHour: 5,
                at: reset,
                resetAt: reset
            ) == nil,
            "projection requires a future reset time"
        )

        check(
            QuotaForecastModel.suggestedConsumptionRatePercentPerHour(
                currentRemainingPercent: 70,
                at: start,
                resetAt: start.addingTimeInterval(3 * 3_600)
            ) == 20,
            "suggestion uses 60 points in three hours to leave ten percent"
        )
        check(
            QuotaForecastModel.suggestedConsumptionRatePercentPerHour(
                currentRemainingPercent: 5,
                at: start,
                resetAt: reset
            ) == 0,
            "suggestion is zero when 90 percent has already been used"
        )
        check(
            QuotaForecastModel.suggestedConsumptionRatePercentPerHour(
                currentRemainingPercent: 70,
                at: start,
                resetAt: nil
            ) == nil,
            "suggestion requires a known future reset"
        )

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("goodbar-quota-forecast-\(UUID().uuidString)", isDirectory: true)
        let historyURL = directory.appendingPathComponent("quota-history.json")
        defer { try? FileManager.default.removeItem(at: directory) }

        let model = QuotaForecastModel(historyFileURL: historyURL)
        try model.record(remainingPercent: 120, for: .fiveHour, resetAt: reset, sampledAt: start)
        try model.record(remainingPercent: 80, for: .sevenDay, resetAt: reset, sampledAt: oneHour)
        check(
            model.samples.count == 2 && model.samples[0].remainingPercent == 100,
            "record stores both windows and clamps provider percentages"
        )
        let restored = QuotaForecastModel(historyFileURL: historyURL)
        check(restored.samples == model.samples, "history is restored from quota-history.json")
        let permissions = (try FileManager.default.attributesOfItem(atPath: historyURL.path)[.posixPermissions] as? NSNumber)?.intValue
        check(permissions == 0o600, "persisted history file has owner-only read/write permissions")

        print("\(passed) quota forecast checks passed")
    }
}
