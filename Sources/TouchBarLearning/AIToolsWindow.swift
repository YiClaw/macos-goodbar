import AppKit
import SwiftUI

@MainActor
final class AIToolsWindow: NSWindowController {
    private let model: AIToolsPanelModel

    init(model: AIToolsPanelModel, openWorkBuddyQuota: @escaping @MainActor () -> Void) {
        self.model = model
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 495),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.title = "AI 额度面板"
        window.contentMinSize = NSSize(width: 545, height: 340)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(
            rootView: AIToolsPanel(model: model, openWorkBuddyQuota: openWorkBuddyQuota)
        )
        window.center()
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present(_ page: AIToolsPage) {
        guard page != .checkIn else { return }
        model.page = page
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if page == .quota {
            Task { await model.prepareQuotaPage() }
        } else {
            Task { await model.refresh(page) }
        }
    }
}

@MainActor
private struct AIToolsPanel: View {
    @ObservedObject var model: AIToolsPanelModel
    let openWorkBuddyQuota: @MainActor () -> Void
    @State private var isEditingKey = false
    @State private var draftKey = ""
    @State private var confirmingRemoval = false
    @State private var otherToolQuotasExpanded = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("AI 工具", selection: Binding(get: { model.page }, set: { page in
                    model.page = page
                    Task {
                        if page == .quota { await model.prepareQuotaPage() }
                        else { await model.refresh(page) }
                    }
                })) {
                    ForEach(AIToolsPage.visibleCases) { page in Text(page.rawValue).tag(page) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 270)
                Spacer()
                if model.page != .checkIn {
                    Button {
                        Task { await model.refreshAllQuota() }
                    } label: {
                        Label("刷新所有额度", systemImage: "arrow.clockwise")
                    }
                    .disabled(model.isRefreshingQuota || model.workBuddyAccounts.isRefreshingAll)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            Divider()
            switch model.page {
            case .quota: quotaPage
            case .checkIn: checkInPage
            }
        }
        .frame(minWidth: 545, minHeight: 340)
        .sheet(isPresented: $isEditingKey, onDismiss: { draftKey = "" }) {
            VStack(alignment: .leading, spacing: 14) {
                Text("OpenCode Go API Key").font(.headline)
                Text("使用适用于 Go 套餐的密钥。GoodBar 将它保存在本机钥匙串。")
                    .foregroundStyle(.secondary)
                SecureField("API Key", text: $draftKey)
                if let notice = model.keyNotice { Text(notice).foregroundStyle(.secondary) }
                HStack {
                    Spacer()
                    Button("取消", role: .cancel) { isEditingKey = false }
                        .keyboardShortcut(.cancelAction)
                    Button("保存并查询") {
                        if model.saveOpenCodeKey(draftKey) {
                            draftKey = ""
                            isEditingKey = false
                            Task { await model.refreshOpenCode() }
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draftKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(22)
            .frame(width: 420)
        }
    }

    private var quotaPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox("GPT / Codex") {
                    VStack(alignment: .leading, spacing: 8) {
                        if model.magpieAccounts.isEmpty {
                            Text(model.magpieIssue ?? "5 小时和 7 天额度等待本机 Magpie 读取。")
                                .foregroundStyle(.secondary)
                            HStack(spacing: 12) {
                                emptyMagpieWindow("5 小时")
                                emptyMagpieWindow("7 天")
                            }
                        } else {
                            Picker("菜单栏显示账号", selection: Binding(
                                get: { model.selectedMagpieAccount?.stableKey ?? "" },
                                set: { model.selectMagpieAccount($0) }
                            )) {
                                ForEach(model.magpieAccounts, id: \.stableKey) { account in
                                    Text(account.displayName).tag(account.stableKey)
                                }
                            }
                            .accessibilityIdentifier("magpie.statusBarAccountPicker")
                            .frame(maxWidth: 360, alignment: .leading)
                            Text(model.magpieReadStatusText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("magpie.readStatus")
                            ForEach(model.magpieAccounts, id: \.stableKey) { account in
                                magpieAccountCard(account)
                            }
                        }
                        HStack {
                            Spacer()
                            Button("刷新全部 Codex 账号") { Task { await model.refreshMagpieAll() } }
                                .accessibilityIdentifier("magpie.refreshAll")
                                .disabled(model.isRefreshingQuota)
                        }
                    }
                }
                DisclosureGroup("其他工具额度", isExpanded: $otherToolQuotasExpanded) {
                    VStack(alignment: .leading, spacing: 12) {
                        GroupBox("WorkBuddy") {
                            WorkBuddyQuotaOverview(accounts: model.workBuddyAccounts, refreshAccount: { id in
                                Task { await model.workBuddyAccounts.refresh(id) }
                            }, manageAccounts: openWorkBuddyQuota)
                        }
                        GroupBox("OpenCode Go · GoodBar 保存的密钥") {
                            VStack(alignment: .leading, spacing: 8) {
                                if model.openCodeKeyUnavailable {
                                    if model.openCodeQuota.reading != nil { quotaContent(model.openCodeQuota) }
                                    Text("GoodBar 已保存的密钥目前无法访问。检查钥匙串后可重新读取；也可打开密钥管理。")
                                        .foregroundStyle(.secondary)
                                    Button("重新检查钥匙串") { model.checkOpenCodeKeyStatus() }
                                } else if model.hasOpenCodeKey || model.openCodeQuota.isRefreshing || model.openCodeQuota.issue != nil {
                                    quotaContent(model.openCodeQuota)
                                } else {
                                    Text("配置适用的 Go API Key 后可查看服务端套餐窗口。")
                                        .foregroundStyle(.secondary)
                                }
                                if let notice = model.keyNotice { Text(notice).foregroundStyle(.secondary) }
                                HStack {
                                    Button(model.hasOpenCodeKey || model.openCodeKeyUnavailable ? "管理 API Key…" : "配置 API Key…") { isEditingKey = true }
                                        .help("只访问 GoodBar 自己保存的 Go API Key")
                                    if model.hasOpenCodeKey {
                                        Button("移除密钥…") { confirmingRemoval = true }
                                            .confirmationDialog("移除 GoodBar 保存的 Go API Key？", isPresented: $confirmingRemoval,
                                                                titleVisibility: .visible) {
                                                Button("移除密钥", role: .destructive) { model.saveOpenCodeKey(nil) }
                                                Button("取消", role: .cancel) {}
                                            }
                                    }
                                    Spacer()
                                    Button("刷新 OpenCode") { Task { await model.refreshOpenCode() } }
                                        .disabled(model.openCodeQuota.isRefreshing || model.isRefreshingQuota || model.openCodeKeyUnavailable || !model.hasOpenCodeKey)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                        }
                    }
                    .padding(.top, 8)
                }
                GroupBox("自动刷新") {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("后台定时刷新额度", isOn: Binding(
                            get: { model.automaticRefreshEnabled },
                            set: { _ = model.setAutomaticRefreshEnabled($0) }
                        ))
                        HStack {
                            Text("刷新间隔")
                            Picker("刷新间隔", selection: Binding(
                                get: { model.refreshIntervalMinutes },
                                set: { _ = model.setRefreshIntervalMinutes($0) }
                            )) {
                                ForEach(AIToolsRefreshPreferences.supportedIntervals, id: \.self) { minutes in
                                    Text("每 \(minutes) 分钟").tag(minutes)
                                }
                            }
                            .labelsHidden()
                            .disabled(!model.automaticRefreshEnabled)
                            Spacer()
                            if let notice = model.refreshSettingsNotice {
                                Text(notice).font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("默认手动；关闭面板后仍按此设置运行")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(6)
                }
            }
            .padding(18)
        }
    }

    private func quotaContent(_ state: AIToolQuotaState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let reading = state.reading {
                ForEach(reading.windows.indices, id: \.self) { index in
                    let window = reading.windows[index]
                    quotaWindow(window, observedAt: window.observedAt ?? reading.collectedAt)
                }
                let source = reading.isLocalRecord ? "本机记录" : (state.issue == nil ? "服务端读数" : "上次服务端读数")
                if let date = reading.collectedAt {
                    Text("\(source) · \(date.formatted(.dateTime.month().day().hour().minute()))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(source) · 时间未知").font(.caption).foregroundStyle(.secondary)
                }
            }
            if state.isRefreshing {
                Text("正在查询…").foregroundStyle(.secondary)
            } else if let issue = state.issue {
                Text((state.reading == nil ? "" : "旧值保留 · ") + issue.message).foregroundStyle(.secondary)
            } else if state.reading == nil {
                Text("尚未查询").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(6)
    }

    private func magpieAccountCard(_ account: MagpieCodexAccount) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(account.displayName).font(.headline)
                    if let issue = account.issue {
                        Text(issue).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("刷新账号") { Task { await model.refreshMagpieAccount(account.stableKey) } }
                        .accessibilityIdentifier("magpie.refresh.\(account.stableKey)")
                }
                magpieWindowRow(account, duration: 300, title: "5 小时")
                magpieWindowRow(account, duration: 10_080, title: "7 天")
            }
        }
        .accessibilityIdentifier("magpie.account.\(account.stableKey)")
    }

    private func magpieWindowRow(_ account: MagpieCodexAccount, duration: Int, title: String) -> some View {
        let window = account.windows.first { $0.durationMinutes == duration }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.subheadline.weight(.medium))
                Spacer()
                if let window {
                    Text("剩余 \(Int(window.remainingPercent.rounded()))%")
                        .font(.system(.body, design: .monospaced).weight(.semibold))
                } else {
                    Text("暂无数据").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if let window {
                ProgressView(value: window.remainingPercent / 100)
                    .accessibilityLabel("\(title)剩余进度")
                    .accessibilityValue("\(Int(window.remainingPercent.rounded()))%")
                Text("Magpie · \(window.isStale() ? "历史读数" : "更新于 \(window.observedAt.formatted(.dateTime.month().day().hour().minute()))")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(window.resetsAt.map { "重置于 \($0.formatted(.dateTime.month().day().hour().minute()))" } ?? "重置时间未知")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView(value: 0).accessibilityLabel("\(title)暂无数据")
                Text("Magpie 未提供此窗口读数")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("magpie.account.\(account.stableKey).window.\(duration)")
    }

    private func emptyMagpieWindow(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.medium))
            Text("暂无数据").font(.system(.body, design: .monospaced).weight(.semibold))
            ProgressView(value: 0).accessibilityLabel("\(title)暂无数据")
            Text("Magpie 未提供").font(.caption).foregroundStyle(.secondary)
            Text("重置时间未知").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(title == "5 小时" ? "magpie.window.300" : "magpie.window.10080")
    }

    private func quotaWindow(_ quota: AIToolQuotaWindow, observedAt: Date?) -> some View {
        let expired = quota.isExpired(at: Date())
        let percent = quota.remainingPercent
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(quota.label)
                Spacer()
                Text("剩余 \((percent / 100).formatted(.percent.precision(.fractionLength(0...1))))")
                    .monospacedDigit()
            }
            ProgressView(value: percent, total: 100)
                .tint(expired ? .secondary : percent <= 10 ? .red : percent <= 20 ? .orange : .accentColor)
                .accessibilityLabel(quota.label)
                .accessibilityValue((percent / 100).formatted(.percent))
            if expired {
                Text("周期已过 · 保留上次读数，待刷新")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let resetsAt = quota.resetsAt {
                Text("重置时间 \(resetsAt.formatted(.dateTime.month().day().hour().minute()))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("重置时间未知")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(observedAt.map { "窗口更新于 \($0.formatted(.dateTime.month().day().hour().minute()))" } ?? "窗口更新时间未知")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var checkInPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox("WorkBuddy 国内版") {
                    HStack {
                        Text("在客户端头像菜单查看当前可用的积分活动。")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("打开 WorkBuddy") { openWorkBuddyApp(.domestic) }
                    }
                    .padding(6)
                }
                GroupBox("WorkBuddy AI") {
                    HStack {
                        Text("按官方规则，在客户端头像菜单手动签到。")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("打开 WorkBuddy AI") { openWorkBuddyApp(.international) }
                    }
                    .padding(6)
                }
            }
            .padding(18)
        }
    }

    private func openWorkBuddyApp(_ product: WorkBuddyProduct) {
        let international = product == .international
        let bundleID = international ? "com.workbuddy.workbuddy-ai" : "com.tencent.workbuddy.mac"
        let workspace = NSWorkspace.shared
        if let app = workspace.urlForApplication(withBundleIdentifier: bundleID) {
            workspace.openApplication(at: app, configuration: .init()) { _, _ in }
        } else {
            let documentation = international
                ? "https://www.workbuddy.ai/docs/workbuddy/check-in-credits"
                : "https://www.workbuddy.cn/docs/workbuddy/Usage"
            if let url = URL(string: documentation) { workspace.open(url) }
        }
    }
}

@MainActor
private struct WorkBuddyQuotaOverview: View {
    @ObservedObject var accounts: WorkBuddyQuotaAccounts
    let refreshAccount: (WorkBuddyAccountID) -> Void
    let manageAccounts: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if accounts.accounts.isEmpty {
                Text(accounts.notice ?? (accounts.isLoading ? "正在载入账号…" : "尚未在 GoodBar 添加账号"))
                    .foregroundStyle(.secondary)
            }
            if accounts.unreadableCount > 0 {
                Text("有 \(accounts.unreadableCount) 个账号记录暂不可读取").foregroundStyle(.secondary)
            }
            ForEach(accounts.accounts, id: \.id) { account in
                let issue = accounts.issue(for: account)
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(account.id.product.title) · \(account.name)").lineLimit(1)
                        if accounts.refreshing.contains(account.id) {
                            Text("正在刷新…").font(.caption).foregroundStyle(.secondary)
                        } else if let issue {
                            let freshness = account.quota == nil ? "" : "历史值 · "
                            let retry = account.quotaRetryAfter.map { " · 可在 \($0.formatted(.dateTime.month().day().hour().minute())) 后重试" } ?? ""
                            Text(freshness + issue.message + retry).font(.caption).foregroundStyle(.secondary)
                        }
                        if let quota = account.quota {
                            if let reset = quota.resetsAt {
                                Text("套餐周期重置 \(reset.formatted(.dateTime.month().day().hour().minute()))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if let expiration = quota.creditsExpireAt {
                                Text("额度到期 \(expiration.formatted(.dateTime.month().day().hour().minute()))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(balanceText(account.quota)).monospacedDigit()
                        if let quota = account.quota {
                            Text("上次更新 \(quota.updatedAt.formatted(.dateTime.month().day().hour().minute()))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Button("刷新") { refreshAccount(account.id) }
                        .disabled(!accounts.canRefresh(account))
                        .help("只刷新此 GoodBar 已添加账号的额度")
                }
            }
            HStack {
                Spacer()
                Button("管理账号与额度…", action: manageAccounts)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(6)
    }

    private func balanceText(_ quota: WorkBuddyQuota?) -> String {
        guard let quota else { return "暂无额度" }
        if quota.unlimited { return "不限量" }
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...4))
        if let remaining = quota.credit?.remaining { return "剩余 \(remaining.formatted(format)) 积分" }
        if let prepaid = quota.prepaid { return "预付余额 \(prepaid.formatted(format))" }
        return "暂无剩余额度"
    }
}
