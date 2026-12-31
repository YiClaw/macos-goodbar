import Foundation

@main
private struct MagpieQuotaLivePrivacyCheck {
    static func main() async {
        do {
            let accounts = try await MagpieCodexQuotaClient().cachedCards()
            let twoDistinctAccounts = accounts.count == 2
                && Set(accounts.map(\.stableKey)).count == 2
                && Set(accounts.map(\.displayName)).count == 2
                && accounts.allSatisfy { !$0.displayName.contains("@") }
            let bothWindowsPresent = accounts.count == 2 && accounts.allSatisfy { account in
                [300, 10_080].allSatisfy { duration in
                    account.windows.contains { $0.durationMinutes == duration }
                }
            }
            let percentagesValid = accounts.count == 2 && accounts.allSatisfy { account in
                account.windows.allSatisfy { $0.remainingPercent.isFinite && (0...100).contains($0.remainingPercent) }
            }
            let sourceAndResetDatesPresent = accounts.count == 2
                && accounts.allSatisfy { account in
                    account.readAt != nil
                        && [300, 10_080].allSatisfy { duration in
                            account.windows.first(where: { $0.durationMinutes == duration })?.resetsAt != nil
                                && account.windows.first(where: { $0.durationMinutes == duration })?.observedAt != nil
                        }
                }
            let resetTimesAreFuture = accounts.count == 2
                && accounts.allSatisfy { account in
                    [300, 10_080].allSatisfy { duration in
                        account.windows.first(where: { $0.durationMinutes == duration })?.resetsAt.map { $0 > Date() } == true
                    }
                }
            print("two_distinct_codex_accounts=\(twoDistinctAccounts)")
            print("five_hour_and_seven_day_windows_present=\(bothWindowsPresent)")
            print("remaining_percentages_valid=\(percentagesValid)")
            print("source_and_reset_timestamps_present=\(sourceAndResetDatesPresent)")
            print("both_reset_times_future=\(resetTimesAreFuture)")
            if !(twoDistinctAccounts && bothWindowsPresent && percentagesValid
                 && sourceAndResetDatesPresent && resetTimesAreFuture) {
                exit(2)
            }
        } catch {
            print("magpie_loopback_read_succeeded=false")
            exit(2)
        }
    }
}
