@main
struct StatusDetailsQuotaForecastCheck {
    private static var failures = 0

    static func main() {
        let rows = StatusDetailsPresentation.quotaForecastRows(
            QuotaForecastSummary(
                fiveHourRatePerHour: 12.34,
                sevenDayRatePerHour: 2.96,
                projectedRemainingAtReset: 38.56,
                recommendedRatePerHour: 10.04,
                hasEnoughData: true
            )
        )

        check(rows.map(\.title) == [
            "5h 窗口消耗速度",
            "7d 窗口消耗速度",
            "预计 5h 重置时剩余百分比",
            "建议",
        ], "forecast presentation names all requested fields")
        check(rows.map(\.value) == [
            "12.3%/小时",
            "3.0%/小时",
            "38.6%",
            "按 10.0%/小时 消耗，可在重置前用完 90% 额度",
        ], "forecast presentation formats both rates, remaining quota, and recommendation")

        let missingRows = StatusDetailsPresentation.quotaForecastRows(nil)
        check(missingRows.count == 4 && missingRows.allSatisfy { $0.value == "暂无足够数据" }, "missing forecast data is explicit for every field")

        let insufficientRows = StatusDetailsPresentation.quotaForecastRows(
            QuotaForecastSummary(
                fiveHourRatePerHour: 12,
                sevenDayRatePerHour: 3,
                projectedRemainingAtReset: 40,
                recommendedRatePerHour: 10,
                hasEnoughData: false
            )
        )
        check(insufficientRows.allSatisfy { $0.value == "暂无足够数据" }, "insufficient history does not display misleading numeric forecasts")

        let invalidRows = StatusDetailsPresentation.quotaForecastRows(
            QuotaForecastSummary(
                fiveHourRatePerHour: .infinity,
                sevenDayRatePerHour: 3,
                projectedRemainingAtReset: 40,
                recommendedRatePerHour: .nan,
                hasEnoughData: true
            )
        )
        check(invalidRows[0].value == "暂无足够数据", "non-finite rates are not rendered")
        check(invalidRows[3].value == "暂无足够数据", "a non-finite recommendation is not rendered")

        if failures > 0 {
            fatalError("FAIL: \(failures) quota forecast checks failed")
        }
        print("PASS: quota forecast labels, formatting, recommendation, and missing-data states")
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ label: String) {
        if condition() {
            print("PASS: \(label)")
        } else {
            failures += 1
            print("FAIL: \(label)")
        }
    }
}
