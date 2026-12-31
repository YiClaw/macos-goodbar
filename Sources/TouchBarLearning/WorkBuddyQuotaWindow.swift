import AppKit

@MainActor
final class WorkBuddyQuotaWindow: NSWindowController, NSWindowDelegate {
    private let accounts: WorkBuddyQuotaAccounts
    private let refreshAllButton = NSButton()
    private let reloadButton = NSButton()
    private let cancelButton = NSButton()
    private let status = NSTextField(wrappingLabelWithString: "")
    private var groups: [WorkBuddyProduct: WorkBuddyQuotaGroup] = [:]
    private var authorizationTask: Task<Void, Never>?
    private var accountsObserver: UUID?

    init(accounts: WorkBuddyQuotaAccounts) {
        self.accounts = accounts
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 535),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "WorkBuddy 额度"
        window.contentMinSize = NSSize(width: 600, height: 360)
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        window.delegate = self
        build()
        accountsObserver = accounts.addChangeObserver { [weak self] in self?.render() }
        render()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if !accounts.isLoaded { Task { await accounts.load() } }
        render()
    }

    func windowWillClose(_ notification: Notification) {
        if accounts.isAuthorizing { authorizationTask?.cancel() }
    }

    private func build() {
        guard let view = window?.contentView else { return }
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 12
        root.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: view.topAnchor, constant: 18),
            root.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            root.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            root.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16)
        ])

        configure(refreshAllButton, title: "全部刷新", selector: #selector(refreshAll))
        configure(reloadButton, title: "重新读取账号", selector: #selector(loadAccounts))
        configure(cancelButton, title: "取消授权", selector: #selector(cancelAuthorization))
        let toolbar = NSStackView(views: [refreshAllButton, reloadButton, cancelButton])
        toolbar.spacing = 8
        root.addArrangedSubview(toolbar)

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let document = WorkBuddyQuotaDocument()
        document.orientation = .vertical
        document.alignment = .leading
        document.spacing = 18
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        root.addArrangedSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalTo: root.widthAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        ])

        for product in WorkBuddyProduct.allCases {
            let group = WorkBuddyQuotaGroup(product: product)
            group.add = { [weak self] in self?.authorize(product) }
            group.refresh = { [weak self] id in
                guard let self else { return }
                Task { await self.accounts.refresh(id) }
            }
            group.reauthorize = { [weak self] id in self?.authorize(product, replacing: id) }
            group.remove = { [weak self] id in self?.confirmRemoval(id) }
            groups[product] = group
            document.addArrangedSubview(group)
            group.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -8).isActive = true
        }

        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        root.addArrangedSubview(status)
        status.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
    }

    private func configure(_ button: NSButton, title: String, selector: Selector) {
        button.title = title
        button.bezelStyle = .rounded
        button.target = self
        button.action = selector
    }

    private func render() {
        let list = accounts.accounts
        refreshAllButton.isEnabled = accounts.isLoaded && !accounts.isRefreshingAll && list.contains { accounts.canRefresh($0) }
        refreshAllButton.title = accounts.isRefreshingAll ? "正在全部刷新…" : "全部刷新"
        reloadButton.isHidden = (accounts.isLoaded && accounts.unreadableCount == 0)
        reloadButton.isEnabled = !accounts.isLoading && !accounts.isAuthorizing && !accounts.isRefreshingAll
            && accounts.refreshing.isEmpty && accounts.changing.isEmpty
        reloadButton.toolTip = accounts.isLoaded
            ? "明确选择后，允许 GoodBar 请求钥匙串授权以重新读取已保存账号"
            : "首次读取只使用不显示系统提示的钥匙串访问"
        cancelButton.isHidden = !accounts.isAuthorizing
        var messages = [accounts.notice].compactMap { $0 }
        if accounts.isLoading { messages.append("正在读取 GoodBar 钥匙串…") }
        if accounts.unreadableCount > 0 {
            messages.append("有 \(accounts.unreadableCount) 条 GoodBar 账号记录暂不可访问。选择“重新读取账号”可打开钥匙串授权入口；原记录会保留。")
        }
        status.stringValue = messages.joined(separator: "\n")
        status.isHidden = messages.isEmpty
        for (product, group) in groups {
            group.render(list.filter { $0.id.product == product }, model: accounts, canAuthorize: authorizationTask == nil)
        }
    }

    @objc private func loadAccounts() {
        Task { await accounts.reloadWithUserInteraction() }
    }
    @objc private func refreshAll() { Task { await accounts.refreshAll() } }
    @objc private func cancelAuthorization() { authorizationTask?.cancel() }

    private func authorize(_ product: WorkBuddyProduct, replacing id: WorkBuddyAccountID? = nil) {
        guard authorizationTask == nil else { return }
        authorizationTask = Task { [weak self] in
            guard let self else { return }
            await accounts.authorize(product, replacing: id) { url in NSWorkspace.shared.open(url) }
            authorizationTask = nil
            render()
        }
        render()
    }

    private func confirmRemoval(_ id: WorkBuddyAccountID) {
        guard let window, let account = accounts.accounts.first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.messageText = "移除 \(account.name)？"
        alert.informativeText = "从这台 Mac 的 GoodBar 中移除该账号的授权和额度记录。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "移除").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn, let self else { return }
            Task { await self.accounts.remove(id) }
        }
    }
}

private final class WorkBuddyQuotaDocument: NSStackView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class WorkBuddyQuotaGroup: NSStackView {
    var add: (() -> Void)?
    var refresh: ((WorkBuddyAccountID) -> Void)?
    var reauthorize: ((WorkBuddyAccountID) -> Void)?
    var remove: ((WorkBuddyAccountID) -> Void)?
    private let addButton = NSButton()
    private let empty = NSTextField(labelWithString: "尚未添加账号")
    private let entries = NSStackView()
    private var order: [WorkBuddyAccountID] = []
    private var rows: [WorkBuddyAccountID: WorkBuddyQuotaRow] = [:]

    init(product: WorkBuddyProduct) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        let title = NSTextField(labelWithString: product.title)
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        addButton.title = "添加账号…"
        addButton.bezelStyle = .rounded
        addButton.setAccessibilityLabel("添加\(product.title)账号")
        addButton.target = self
        addButton.action = #selector(addAccount)
        let header = NSStackView(views: [title, NSView(), addButton])
        header.alignment = .centerY
        addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        let separator = NSBox()
        separator.boxType = .separator
        addArrangedSubview(separator)
        separator.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        empty.textColor = .secondaryLabelColor
        addArrangedSubview(empty)
        entries.orientation = .vertical
        entries.alignment = .leading
        entries.spacing = 12
        addArrangedSubview(entries)
        entries.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func addAccount() { add?() }

    func render(_ accounts: [WorkBuddyAccount], model: WorkBuddyQuotaAccounts, canAuthorize: Bool) {
        addButton.isEnabled = model.isLoaded && canAuthorize
        empty.isHidden = !model.isLoaded || !accounts.isEmpty
        entries.isHidden = accounts.isEmpty
        let ids = accounts.map(\.id)
        if order != ids {
            for row in entries.arrangedSubviews { row.removeFromSuperview() }
            for id in order where !ids.contains(id) { rows.removeValue(forKey: id) }
            for id in ids {
                let row = rows[id] ?? WorkBuddyQuotaRow(
                    refresh: { [weak self] in self?.refresh?(id) },
                    reauthorize: { [weak self] in self?.reauthorize?(id) },
                    remove: { [weak self] in self?.remove?(id) }
                )
                rows[id] = row
                entries.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: entries.widthAnchor).isActive = true
            }
            order = ids
        }
        for account in accounts { rows[account.id]?.render(account, model: model, canAuthorize: canAuthorize) }
    }
}

@MainActor
private final class WorkBuddyQuotaRow: NSStackView {
    private let name = NSTextField(labelWithString: "")
    private let identity = NSTextField(labelWithString: "")
    private let quantity = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let refreshButton = NSButton()
    private let authorizeButton = NSButton()
    private let removeButton = NSButton()
    private let refresh: () -> Void
    private let reauthorize: () -> Void
    private let remove: () -> Void

    init(refresh: @escaping () -> Void, reauthorize: @escaping () -> Void, remove: @escaping () -> Void) {
        self.refresh = refresh
        self.reauthorize = reauthorize
        self.remove = remove
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 4
        name.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for (button, title, action) in [(refreshButton, "刷新", #selector(refreshAccount)),
                                        (authorizeButton, "重新授权…", #selector(reauthorizeAccount)),
                                        (removeButton, "移除…", #selector(removeAccount))] {
            button.title = title
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.target = self
            button.action = action
        }
        let header = NSStackView(views: [name, NSView(), refreshButton, authorizeButton, removeButton])
        header.alignment = .centerY
        header.spacing = 6
        identity.lineBreakMode = .byTruncatingMiddle
        identity.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        identity.textColor = .secondaryLabelColor
        detail.textColor = .secondaryLabelColor
        for view in [header, identity, quantity, detail] as [NSView] {
            addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func refreshAccount() { refresh() }
    @objc private func reauthorizeAccount() { reauthorize() }
    @objc private func removeAccount() { remove() }

    func render(_ account: WorkBuddyAccount, model: WorkBuddyQuotaAccounts, canAuthorize: Bool) {
        name.stringValue = account.name
        name.toolTip = account.name
        var description = "GoodBar 保存的 \(account.id.product.title)账号"
        if account.id.enterpriseID != nil { description += " · 团队授权" }
        identity.stringValue = description
        identity.toolTip = description
        refreshButton.setAccessibilityLabel("刷新\(account.name)的额度")
        authorizeButton.setAccessibilityLabel("重新授权\(account.name)")
        removeButton.setAccessibilityLabel("移除\(account.name)")
        let working = model.refreshing.contains(account.id) || model.changing.contains(account.id)
        refreshButton.isEnabled = model.canRefresh(account)
        authorizeButton.isEnabled = !working && canAuthorize
        removeButton.isEnabled = !working

        let issue = model.issue(for: account)
        var info: [String] = []
        if let issue {
            let prefix = account.quota != nil && issue != .storage ? "旧值 · " : ""
            info.append(prefix + issue.message)
        }
        if model.refreshing.contains(account.id) { info.append("正在刷新…") }
        if let quota = account.quota {
            quantity.stringValue = quotaText(quota)
            info.append("更新于 \(dateText(quota.updatedAt))")
            if model.isQuotaStale(account) { info.append("旧值 · 周期已过，待刷新") }
            if let reset = quota.resetsAt { info.append("周期重置 \(dateText(reset))") }
            else { info.append("重置时间未知") }
            if let expiration = quota.creditsExpireAt { info.append("最近到期 \(dateText(expiration))") }
            else { info.append("到期时间未知") }
        } else {
            quantity.stringValue = "暂无额度数据"
        }
        detail.stringValue = info.joined(separator: "  ·  ")
        detail.isHidden = info.isEmpty
        quantity.textColor = issue == nil && account.quota != nil ? .labelColor : .secondaryLabelColor
    }

    private func quotaText(_ quota: WorkBuddyQuota) -> String {
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...4))
        var values: [String] = []
        if quota.unlimited { values.append("不限量") }
        if let remaining = quota.credit?.remaining { values.append("剩余 \(remaining.formatted(format)) 积分") }
        if let limit = quota.credit?.limit { values.append("总额 \(limit.formatted(format))") }
        if let used = quota.credit?.used { values.append("已用 \(used.formatted(format))") }
        if let prepaid = quota.prepaid { values.append("预付余额 \(prepaid.formatted(format))") }
        return values.joined(separator: "  ·  ")
    }

    private func dateText(_ date: Date) -> String {
        date.formatted(.dateTime.year().month().day().hour().minute())
    }
}
