import Foundation

private struct PomodoroFixture: Encodable {
    let phase: PomodoroModel.Phase
    let remainingSeconds: Int
    let isRunning: Bool
    let endDate: Date?
    let completedToday: Int
    let totalCompleted: Int
    let statsDayStart: TimeInterval
    let focusDuration: Int
    let shortBreakDuration: Int
    let longBreakDuration: Int
    let todayFocusMinutes: Int
    let totalFocusMinutes: Int
}

@main @MainActor struct PomodoroModelCheck {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("goodbar-pomodoro-check-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        var passed = 0
        func check(_ condition: Bool, _ message: String) {
            precondition(condition, message)
            passed += 1
            print("PASS: \(message)")
        }

        let defaultsFile = directory.appendingPathComponent("defaults.json")
        let defaults = PomodoroModel(stateFileURL: defaultsFile, restoreState: false)
        check(PomodoroModel.focusDuration == 25 * 60
              && PomodoroModel.shortBreakDuration == 5 * 60
              && PomodoroModel.longBreakDuration == 15 * 60,
              "static defaults remain 25/5/15 minutes")
        check(defaults.focusDuration == 25 * 60
              && defaults.shortBreakDuration == 5 * 60
              && defaults.longBreakDuration == 15 * 60,
              "new models use the default 25/5/15 minute durations")

        let customFile = directory.appendingPathComponent("custom.json")
        let custom = PomodoroModel(stateFileURL: customFile, restoreState: false)
        custom.focusDuration = 37 * 60
        custom.shortBreakDuration = 7 * 60
        custom.longBreakDuration = 19 * 60
        let restoredCustom = PomodoroModel(stateFileURL: customFile)
        check(restoredCustom.focusDuration == 37 * 60
              && restoredCustom.shortBreakDuration == 7 * 60
              && restoredCustom.longBreakDuration == 19 * 60,
              "custom durations persist and restore from the state file")

        let legacyFile = directory.appendingPathComponent("legacy.json")
        let legacyState: [String: Any] = [
            "phase": "focus", "remainingSeconds": 1500, "isRunning": false,
            "completedToday": 3, "totalCompleted": 12,
            "statsDayStart": Calendar.current.startOfDay(for: Date()).timeIntervalSince1970,
        ]
        try JSONSerialization.data(withJSONObject: legacyState).write(to: legacyFile)
        let restoredLegacy = PomodoroModel(stateFileURL: legacyFile)
        check(restoredLegacy.focusDuration == 25 * 60
              && restoredLegacy.shortBreakDuration == 5 * 60
              && restoredLegacy.longBreakDuration == 15 * 60
              && restoredLegacy.todayFocusMinutes == 0
              && restoredLegacy.totalFocusMinutes == 0,
              "legacy state without new fields restores with defaults")

        let accumulationFile = directory.appendingPathComponent("accumulation.json")
        try writeFixture(
            to: accumulationFile,
            phase: .focus,
            completedToday: 2,
            totalCompleted: 5,
            focusDuration: 37 * 60,
            todayFocusMinutes: 12,
            totalFocusMinutes: 88,
            expired: true
        )
        let accumulated = PomodoroModel(stateFileURL: accumulationFile)
        check(accumulated.todayFocusMinutes == 49 && accumulated.totalFocusMinutes == 125,
              "completed focus duration is added to today's and lifetime focus minutes")
        check(accumulated.completedToday == 3 && accumulated.totalCompleted == 6,
              "focus completion still updates completed-session counters")
        accumulated.pause()

        for completedBefore in 0..<4 {
            let focusFile = directory.appendingPathComponent("round-\(completedBefore + 1)-focus.json")
            try writeFixture(
                to: focusFile,
                phase: .focus,
                completedToday: completedBefore,
                totalCompleted: completedBefore,
                expired: true
            )
            let afterFocus = PomodoroModel(stateFileURL: focusFile)
            let expectedBreak: PomodoroModel.Phase = completedBefore == 3 ? .longBreak : .shortBreak
            check(afterFocus.phase == expectedBreak && afterFocus.completedToday == completedBefore + 1,
                  "focus round \(completedBefore + 1) automatically selects the expected break")
            afterFocus.pause()

            let breakFile = directory.appendingPathComponent("round-\(completedBefore + 1)-break.json")
            try writeFixture(
                to: breakFile,
                phase: expectedBreak,
                completedToday: completedBefore + 1,
                totalCompleted: completedBefore + 1,
                expired: true
            )
            let afterBreak = PomodoroModel(stateFileURL: breakFile)
            check(afterBreak.phase == .focus && afterBreak.remaining == PomodoroModel.focusDuration,
                  "completed break returns to a fresh focus phase")
        }

        print("\(passed) Pomodoro model checks passed")
    }

    private static func writeFixture(
        to url: URL,
        phase: PomodoroModel.Phase,
        completedToday: Int,
        totalCompleted: Int,
        focusDuration: Int = PomodoroModel.focusDuration,
        todayFocusMinutes: Int = 0,
        totalFocusMinutes: Int = 0,
        expired: Bool
    ) throws {
        let fixture = PomodoroFixture(
            phase: phase,
            remainingSeconds: 1,
            isRunning: expired,
            endDate: expired ? Date().addingTimeInterval(-1) : nil,
            completedToday: completedToday,
            totalCompleted: totalCompleted,
            statsDayStart: Calendar.current.startOfDay(for: Date()).timeIntervalSince1970,
            focusDuration: focusDuration,
            shortBreakDuration: PomodoroModel.shortBreakDuration,
            longBreakDuration: PomodoroModel.longBreakDuration,
            todayFocusMinutes: todayFocusMinutes,
            totalFocusMinutes: totalFocusMinutes
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(fixture).write(to: url)
    }
}
