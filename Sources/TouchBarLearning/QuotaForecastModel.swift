import Foundation

enum QuotaForecastWindow: String, Codable, CaseIterable {
    case fiveHour
    case sevenDay

    var duration: TimeInterval {
        switch self {
        case .fiveHour: return 5 * 60 * 60
        case .sevenDay: return 7 * 24 * 60 * 60
        }
    }
}

struct QuotaForecastSample: Codable, Equatable {
    let window: QuotaForecastWindow
    let remainingPercent: Double
    let sampledAt: Date
    let resetAt: Date?

    init(
        window: QuotaForecastWindow,
        remainingPercent: Double,
        sampledAt: Date,
        resetAt: Date? = nil
    ) {
        self.window = window
        self.remainingPercent = remainingPercent
        self.sampledAt = sampledAt
        self.resetAt = resetAt
    }
}

final class QuotaForecastModel {
    private struct PersistedHistory: Codable {
        let schemaVersion: Int
        let samples: [QuotaForecastSample]
    }

    static let targetUsagePercent = 90.0
    private static let schemaVersion = 1
    private static let maximumSampleCount = 20_000

    static var defaultHistoryFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/GoodBar", isDirectory: true)
            .appendingPathComponent("quota-history.json")
    }

    private(set) var samples: [QuotaForecastSample] = []

    private let fileManager: FileManager
    private let historyFileURL: URL

    init(
        historyFileURL: URL = QuotaForecastModel.defaultHistoryFileURL,
        fileManager: FileManager = .default,
        restoreHistory: Bool = true
    ) {
        self.historyFileURL = historyFileURL
        self.fileManager = fileManager
        if restoreHistory { restore() }
    }

    /// Records one quota window. Call once for each available 5h/7d reading.
    /// Percentages outside the provider's range are clamped before storage.
    func record(
        remainingPercent: Int?,
        for window: QuotaForecastWindow,
        resetAt: Date?,
        sampledAt: Date
    ) throws {
        guard let remainingPercent else { return }
        let sample = QuotaForecastSample(
            window: window,
            remainingPercent: min(100, max(0, Double(remainingPercent))),
            sampledAt: sampledAt,
            resetAt: resetAt
        )

        if let existingIndex = samples.firstIndex(where: {
            $0.window == window && $0.sampledAt == sampledAt
        }) {
            samples[existingIndex] = sample
        } else {
            samples.append(sample)
        }

        samples.sort { $0.sampledAt < $1.sampledAt }
        trimHistory()
        try persist()
    }

    func consumptionRatePercentPerHour(
        for window: QuotaForecastWindow,
        at now: Date
    ) -> Double? {
        Self.consumptionRatePercentPerHour(from: samples, for: window, at: now)
    }

    func projectedRemainingPercent(
        currentRemainingPercent: Double,
        for window: QuotaForecastWindow,
        at now: Date,
        resetAt: Date?
    ) -> Double? {
        guard let rate = consumptionRatePercentPerHour(for: window, at: now) else { return nil }
        return Self.projectedRemainingPercent(
            currentRemainingPercent: currentRemainingPercent,
            consumptionRatePercentPerHour: rate,
            at: now,
            resetAt: resetAt
        )
    }

    func suggestedConsumptionRatePercentPerHour(
        currentRemainingPercent: Double,
        at now: Date,
        resetAt: Date?
    ) -> Double? {
        Self.suggestedConsumptionRatePercentPerHour(
            currentRemainingPercent: currentRemainingPercent,
            at: now,
            resetAt: resetAt
        )
    }

    /// Uses the first and last valid observations in the active quota window.
    /// Out-of-order inputs are sorted, and readings from a previous reset cycle
    /// are excluded so a quota refill cannot look like negative consumption.
    static func consumptionRatePercentPerHour(
        from samples: [QuotaForecastSample],
        for window: QuotaForecastWindow,
        at now: Date
    ) -> Double? {
        let cutoff = now.addingTimeInterval(-window.duration)
        let ordered = samples
            .filter {
                $0.window == window &&
                $0.sampledAt >= cutoff &&
                $0.sampledAt <= now &&
                $0.remainingPercent.isFinite
            }
            .sorted { $0.sampledAt < $1.sampledAt }

        guard let latest = ordered.last else { return nil }
        let currentCycle = ordered.filter { $0.resetAt == latest.resetAt }
        guard let first = currentCycle.first,
              let last = currentCycle.last
        else { return nil }

        let elapsedHours = last.sampledAt.timeIntervalSince(first.sampledAt) / 3_600
        guard elapsedHours > 0, elapsedHours.isFinite else { return nil }

        let firstRemaining = min(100, max(0, first.remainingPercent))
        let lastRemaining = min(100, max(0, last.remainingPercent))
        let rate = (firstRemaining - lastRemaining) / elapsedHours
        guard rate.isFinite else { return nil }
        return max(0, rate)
    }

    /// Projects a bounded remaining percentage at a known future reset time.
    static func projectedRemainingPercent(
        currentRemainingPercent: Double,
        consumptionRatePercentPerHour: Double,
        at now: Date,
        resetAt: Date?
    ) -> Double? {
        guard currentRemainingPercent.isFinite,
              consumptionRatePercentPerHour.isFinite,
              consumptionRatePercentPerHour >= 0,
              let hoursUntilReset = hoursUntilReset(at: now, resetAt: resetAt)
        else { return nil }

        let current = min(100, max(0, currentRemainingPercent))
        return min(100, max(0, current - consumptionRatePercentPerHour * hoursUntilReset))
    }

    /// Rate needed to consume 90% of the full quota by reset, leaving 10%.
    static func suggestedConsumptionRatePercentPerHour(
        currentRemainingPercent: Double,
        at now: Date,
        resetAt: Date?,
        targetUsagePercent: Double = targetUsagePercent
    ) -> Double? {
        guard currentRemainingPercent.isFinite,
              targetUsagePercent.isFinite,
              (0...100).contains(targetUsagePercent),
              let hoursUntilReset = hoursUntilReset(at: now, resetAt: resetAt)
        else { return nil }

        let current = min(100, max(0, currentRemainingPercent))
        let targetRemaining = 100 - targetUsagePercent
        return max(0, current - targetRemaining) / hoursUntilReset
    }

    private static func hoursUntilReset(at now: Date, resetAt: Date?) -> Double? {
        guard let resetAt else { return nil }
        let hours = resetAt.timeIntervalSince(now) / 3_600
        guard hours > 0, hours.isFinite else { return nil }
        return hours
    }

    private func restore() {
        guard let data = try? Data(contentsOf: historyFileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let persisted = try? decoder.decode(PersistedHistory.self, from: data),
              persisted.schemaVersion == Self.schemaVersion
        else { return }

        samples = persisted.samples
            .filter { $0.remainingPercent.isFinite }
            .map {
                QuotaForecastSample(
                    window: $0.window,
                    remainingPercent: min(100, max(0, $0.remainingPercent)),
                    sampledAt: $0.sampledAt,
                    resetAt: $0.resetAt
                )
            }
            .sorted { $0.sampledAt < $1.sampledAt }
        trimHistory()
    }

    private func trimHistory() {
        guard let newestSampleDate = samples.last?.sampledAt else { return }
        let cutoff = newestSampleDate.addingTimeInterval(-QuotaForecastWindow.sevenDay.duration)
        samples.removeAll { $0.sampledAt < cutoff }
        if samples.count > Self.maximumSampleCount {
            samples.removeFirst(samples.count - Self.maximumSampleCount)
        }
    }

    private func persist() throws {
        let directoryURL = historyFileURL.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(PersistedHistory(schemaVersion: Self.schemaVersion, samples: samples))
        try data.write(to: historyFileURL, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: historyFileURL.path)
    }
}
