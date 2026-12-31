import AppKit
import Foundation
import SystemMonitoring

@main @MainActor struct SmartSummaryCheck {
    static func main() {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ label: String) {
            precondition(condition(), label)
            checks += 1
            print("PASS: " + label)
        }

        let quotaKey = TouchBarPluginKey.gptUsage
        let pairedFiveHourOnly = StatusBarSummaryPresentation.pairedCodexQuotaKeys(
            [TouchBarPluginKey.todayTokens, quotaKey, TouchBarPluginKey.pomodoro]
        )
        check(pairedFiveHourOnly == [TouchBarPluginKey.todayTokens, quotaKey, TouchBarPluginKey.pomodoro],
              "legacy layouts that selected either Codex window keep one paired quota slot in place")
        let pairedSevenDayOnly = StatusBarSummaryPresentation.pairedCodexQuotaKeys(
            [TouchBarPluginKey.pomodoro, TouchBarPluginKey.gptUsage7d, TouchBarPluginKey.todayTokens]
        )
        check(pairedSevenDayOnly == [TouchBarPluginKey.pomodoro, quotaKey, TouchBarPluginKey.todayTokens],
              "legacy 7-day layouts also map to the paired status-bar summary")
        check(StatusBarSummaryPresentation.pairedCodexQuotaKeys([TouchBarPluginKey.todayTokens])
              == [TouchBarPluginKey.todayTokens],
              "layouts that hide both Codex quota entries keep quota hidden")
        check(StatusBarSummaryPresentation.pairedCodexQuotaKeys([quotaKey, TouchBarPluginKey.gptUsage7d]) == [quotaKey],
              "selecting both legacy quota entries does not duplicate the account summary")
        let legacy = StatusBarSummaryPresentation.make(keys: [quotaKey]) { _ in "80%" }
        check(legacy.visibleKeys == [quotaKey] && legacy.overflowKeys.isEmpty
              && legacy.attributedTitle.string == "80%" && !legacy.accessibilityText.contains("已折叠"),
              "legacy call keeps its existing compact presentation")

        let priorityKeys = ["script.before", "custom.middle", quotaKey, "custom.after"]
        let priority = StatusBarSummaryPresentation.make(
            keys: priorityKeys,
            maximumItemWidth: 100,
            smart: true
        ) { key in key == quotaKey ? "80%" : "A" }
        check(priority.visibleKeys.contains(quotaKey) && priority.attributedTitle.string.contains("80%"),
              "smart mode reserves a visible slot for a quota value")
        check(priority.visibleKeys == priorityKeys.filter { priority.visibleKeys.contains($0) }
              && Set(priority.visibleKeys).count == priority.visibleKeys.count,
              "visible items retain user order and contain no duplicates")
        check(priority.itemLength <= 100 && !priority.overflowKeys.isEmpty
              && priority.attributedTitle.string.contains("···"),
              "a constrained smart summary stays within its width and marks overflow")

        let exactFitText = "Build · 1"
        let summaryFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let exactFitWidth = ceil((exactFitText as NSString).size(withAttributes: [.font: summaryFont]).width)
        let exactFit = StatusBarSummaryPresentation.make(
            keys: ["custom.build", "custom.count"],
            maximumItemWidth: 36 + exactFitWidth,
            smart: true
        ) { $0 == "custom.build" ? "Build" : "1" }
        check(exactFit.visibleKeys == ["custom.build", "custom.count"]
              && exactFit.overflowKeys.isEmpty
              && exactFit.attributedTitle.string == exactFitText,
              "all values remain visible when the complete title fits but the final value is narrower than the overflow marker")

        let noHalfNumber = StatusBarSummaryPresentation.make(
            keys: [quotaKey],
            maximumItemWidth: 72,
            smart: true
        ) { _ in "42% remaining" }
        check(noHalfNumber.visibleKeys.isEmpty && noHalfNumber.overflowKeys == [quotaKey]
              && !noHalfNumber.attributedTitle.string.contains("42%")
              && noHalfNumber.accessibilityText.contains("42% remaining"),
              "an oversized quota is collapsed whole rather than cut into a partial number")

        let scriptKeys = ["script.weather", "script.build"]
        var calls: [String: Int] = [:]
        let scripts = StatusBarSummaryPresentation.make(
            keys: [scriptKeys[0], scriptKeys[0], scriptKeys[1]],
            maximumItemWidth: 420,
            smart: true
        ) { key in
            calls[key, default: 0] += 1
            return key == scriptKeys[0] ? "☀ 21°C" : "Build OK"
        }
        check(scripts.visibleKeys == scriptKeys && scripts.overflowKeys.isEmpty
              && scripts.attributedTitle.string == "☀ 21°C · Build OK",
              "custom script values display in full")
        check(calls[scriptKeys[0]] == 1 && calls[scriptKeys[1]] == 1,
              "duplicate keys are removed before values are evaluated")

        let inline = StatusBarSummaryPresentation.make(
            keys: [TouchBarPluginKey.devinUsage7d, "custom.cpu"],
            maximumItemWidth: 220,
            smart: true
        ) { key in key == TouchBarPluginKey.devinUsage7d ? "88%" : "CPU 42%" }
        check(inline.visibleKeys.count == 2
              && inline.attributedTitle.string.contains(String(StatusBarSummaryPresentation.devinIconToken))
              && inline.accessibilityText.contains("Devin 88%")
              && !inline.accessibilityText.contains(String(StatusBarSummaryPresentation.devinIconToken)),
              "inline icon spacing and accessible Devin text are preserved")

        let collapsed = StatusBarSummaryPresentation.make(
            keys: ["script.long-reading"],
            maximumItemWidth: 68,
            smart: true
        ) { _ in "123456789%" }
        check(collapsed.itemLength <= 68 && collapsed.overflowKeys == ["script.long-reading"]
              && collapsed.accessibilityText.contains("已折叠内容")
              && collapsed.accessibilityText.contains("script.long-reading")
              && collapsed.accessibilityText.contains("123456789%"),
              "narrow overflow names every collapsed item and its full value for accessibility")

        print("\(checks) smart summary checks passed")
    }
}
