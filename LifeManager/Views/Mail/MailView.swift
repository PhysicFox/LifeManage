import SwiftUI
import SwiftData
import OSLog

// MARK: - 邮件精选主页
//
// 邮件与 AI 分级决策持久化在 KnownMail(SwiftData):
// - 刷新只做增量 upsert,已判级别/手动标定不会被覆盖
// - 超出收取窗口(5 天/60 封)的历史邮件保留显示
// - 支持手动"标为重点/忽略",优先级高于 AI
// - 刷新失败或切 Tab 取消时,已收取邮件与重点全部保留

struct MailView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \MailAccount.createdAt) private var accounts: [MailAccount]
    @Query(sort: \KnownMail.updatedAt, order: .reverse) private var knownMails: [KnownMail]

    @State private var syncing = false
    @State private var statusText: String?
    @State private var filter = 0 // 0=重点 1=全部
    private struct AccountRoute: Identifiable {
        let id: UUID
        var editing: MailAccount?
        static var add: Self { Self(id: UUID(), editing: nil) }
        static func edit(_ account: MailAccount) -> Self { Self(id: account.id, editing: account) }
    }
    @State private var route: AccountRoute?
    @State private var syncTask: Task<Void, Never>?
    private let logger = Logger(subsystem: "com.avakw1.lifemanager", category: "Mail")
    @State private var didAutoSync = false

    var body: some View {
        NavigationStack {
            Group {
                if accounts.isEmpty {
                    emptyState
                } else {
                    content
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("邮件")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if !accounts.isEmpty {
                        Button { Task { await syncAll() } } label: {
                            if syncing { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                        }
                        .disabled(syncing)
                        .accessibilityLabel("刷新邮件")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ForEach(accounts) { account in
                            Button {
                                route = .edit(account)
                            } label: {
                                Label(account.displayName, systemImage: "envelope")
                            }
                        }
                        Divider()
                        Button {
                            route = .add
                        } label: {
                            Label("添加邮箱账号", systemImage: "plus")
                        }
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("邮件账号管理")
                }
            }
            .sheet(item: $route, onDismiss: {
                if !didAutoSync && !accounts.isEmpty { Task { await syncAll() } }
            }) { route in
                MailAccountSheet(editing: route.editing, onSaved: { didAutoSync = false })
            }
            .task(id: accountIdentity) {
                // 每次启动首次进入邮件页必定同步一次(收取新邮件);
                // 失败/取消保留 KnownMail 里的旧数据,不会清空列表
                if !didAutoSync && !accounts.isEmpty {
                    await syncAll()
                }
            }
        }
    }

    // MARK: 空状态

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "envelope.open.fill")
                .font(.system(size: 46))
                .foregroundStyle(.tertiary)
            Text("还没有添加邮箱账号")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text("通过 IMAP 连接你的邮箱(学校邮箱/163/QQ 等),\nAI 会自动挑出学业、缴费等重点邮件。")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
            Button {
                route = .add
            } label: {
                Label("添加邮箱账号", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.top, 120)
    }

    // MARK: 主内容

    private var decisions: [String: KnownMail] {
        Dictionary(knownMails.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private var mails: [KnownMail] {
        let active = activeAccountIDs
        return knownMails.filter { active.contains($0.accountID) }
    }

    private var activeAccountIDs: Set<UUID> {
        Set(accounts.filter(\.isActive).map(\.id))
    }

    /// 有效级别:手动标定 > 已存决策 > 本地规则即时判定
    private func effectiveLevel(_ mail: KnownMail, decisions: [String: KnownMail]) -> String {
        if let known = decisions[mail.key] {
            if known.pinned { return known.level == "ignore" ? "ignore" : "focus" }
            if known.level != "unset" { return known.level }
        }
        return MailRules.classify([mail.asFetched])[mail.asFetched.id]?.level ?? "normal"
    }

    private var content: some View {
        VStack(spacing: 0) {
            Picker("筛选", selection: $filter) {
                Text("重点 \(focusCount > 0 ? "\(focusCount)" : "")").tag(0)
                Text("全部").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            if syncing && mails.isEmpty {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在收取邮件…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 90)
                Spacer()
            } else {
                mailList
            }
        }
    }

    private var focusCount: Int {
        let map = decisions
        return mails.filter { effectiveLevel($0, decisions: map) == "focus" }.count
    }

    private var shownMails: [KnownMail] {
        let map = decisions
        if filteringFocus {
            return mails.filter { effectiveLevel($0, decisions: map) == "focus" }
        }
        return mails
    }

    private var mailList: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                if let statusText {
                    Label(statusText, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .cardStyle(padding: 10)
                }
                if shownMails.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: filteringFocus ? "sparkles" : "tray")
                            .font(.largeTitle)
                            .foregroundStyle(.tertiary)
                        Text(filteringFocus ? "暂无重点邮件,下拉可重新检查" : "暂无邮件,下拉刷新")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 70)
                }
                let map = decisions
                ForEach(shownMails) { mail in
                    mailRow(mail, decisions: map)
                }
                Text("筛选依据:发件人 + 主题 + 摘要(由 AI 判断,全文不会上传);长按邮件可手动标定重点")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 6)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 30)
        }
        .scrollBounceBehavior(.always)
        .refreshable { await syncAll() }
    }

    private var filteringFocus: Bool { filter == 0 }

    // MARK: 行

    private func mailRow(_ mail: KnownMail, decisions: [String: KnownMail]) -> some View {
        let level = effectiveLevel(mail, decisions: decisions)
        let known = decisions[mail.key]
        let reason = known?.reason ?? ""
        let isFocus = level == "focus"
        let isIgnored = level == "ignore"
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if isFocus && !(known?.pinned ?? false) {
                    Text("重点")
                        .font(.caption2.bold())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Theme.intake.opacity(0.15), in: Capsule())
                        .foregroundStyle(Theme.intake)
                }
                if known?.pinned == true {
                    Label(known?.level == "ignore" ? "已忽略" : "已标重点",
                          systemImage: known?.level == "ignore" ? "eye.slash" : "star.fill")
                        .font(.caption2.bold())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(known?.level == "ignore" ? Color(.systemGray5) : Theme.intake.opacity(0.15), in: Capsule())
                        .foregroundStyle(known?.level == "ignore" ? .secondary : Theme.intake)
                }
                Text(displaySender(mail))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text(relativeTime(mail.date))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Text(mail.subject.isEmpty ? "(无主题)" : mail.subject)
                .font(.subheadline.weight(isFocus ? .semibold : .regular))
                .strikethrough(isIgnored)
                .lineLimit(2)
            if !mail.snippet.isEmpty && !isIgnored {
                Text(mail.snippet)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if isFocus && !reason.isEmpty {
                Label(reason, systemImage: "sparkle")
                    .font(.caption2)
                    .foregroundStyle(Theme.intake)
                    .lineLimit(1)
            }
            if accounts.count > 1 {
                Text(mail.accountName)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(padding: 12)
        .contextMenu {
            if known?.pinned == true {
                Button {
                    unpin(mail)
                } label: {
                    Label("取消手动标定", systemImage: "star.slash")
                }
            } else {
                Button {
                    pin(mail, level: "focus", reason: "手动标重点")
                } label: {
                    Label("标为重点", systemImage: "star.fill")
                }
                Button {
                    pin(mail, level: "ignore", reason: "手动忽略")
                } label: {
                    Label("忽略此邮件", systemImage: "eye.slash")
                }
            }
        }
    }

    private func pin(_ mail: KnownMail, level: String, reason: String) {
        mail.pinned = true
        mail.level = level
        mail.reason = reason
        mail.updatedAt = Date()
        try? context.save()
    }

    private func unpin(_ mail: KnownMail) {
        mail.pinned = false
        mail.level = "unset"
        mail.reason = ""
        mail.updatedAt = Date()
        try? context.save()
    }

    private func displaySender(_ mail: KnownMail) -> String {
        if !mail.fromName.isEmpty && mail.fromName != mail.fromAddress {
            return mail.fromName
        }
        return mail.fromAddress
    }

    private func relativeTime(_ date: Date?) -> String {
        guard let date else { return "" }
        if Calendar.current.isDateInToday(date) {
            return "今天 \(date.asTimeString)"
        }
        if Calendar.current.isDateInYesterday(date) {
            return "昨天 \(date.asTimeString)"
        }
        return date.asShortDateString
    }

    // MARK: 同步

    private var accountIdentity: String {
        accounts.map { "\($0.id)-\($0.host)-\($0.port)-\($0.isActive)" }.joined(separator: "|")
    }

    /// 刷新任务独立于 SwiftUI .task / .refreshable，页面取消等待不取消收取。
    private func syncAll() async {
        if let syncTask { await syncTask.value; return }
        didAutoSync = true
        let task = Task { @MainActor in
            await performSync()
            syncTask = nil
        }
        syncTask = task
        await task.value
    }

    /// 把新收取的邮件 upsert 进 KnownMail;保留已判级别与手动标定
    private func upsertFetched(_ fetched: [FetchedMail]) {
        let existing = Dictionary(knownMails.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        for mail in fetched {
            if let known = existing[mail.id] {
                known.accountName = mail.accountName
                known.messageID = mail.messageID
                known.fromName = mail.fromName
                known.fromAddress = mail.fromAddress
                known.subject = mail.subject
                known.snippet = mail.snippet
                if let d = mail.date { known.date = d }
                known.isSeen = mail.isSeen
                known.updatedAt = Date()
            } else {
                context.insert(KnownMail(
                    key: mail.id,
                    accountID: mail.accountID,
                    accountName: mail.accountName,
                    uid: mail.uid,
                    messageID: mail.messageID,
                    fromName: mail.fromName,
                    fromAddress: mail.fromAddress,
                    subject: mail.subject,
                    snippet: mail.snippet,
                    date: mail.date,
                    isSeen: mail.isSeen
                ))
            }
        }
        try? context.save()
    }

    private func performSync() async {
        syncing = true
        statusText = nil
        logger.notice("Mail refresh started")
        defer { syncing = false }
        let snapshot = accounts.filter(\.isActive).map { account in
            (id: account.id, name: account.displayName,
             config: IMAPAccountConfig(host: account.host, port: account.port,
                                       username: account.email, password: Keychain.loadMailSecret(for: account.id)))
        }
        var successful: Set<UUID> = []
        var errors: [String] = []
        var fetchedTotal = 0
        for account in snapshot {
            guard !account.config.password.isEmpty else {
                errors.append("\(account.name)：未保存密码，请编辑账号后重新保存")
                continue
            }
            let client = IMAPClient(config: account.config, accountID: account.id, accountName: account.name)
            do {
                let fetched = try await client.fetchRecent(days: 5, limit: 60)
                upsertFetched(fetched)
                successful.insert(account.id)
                fetchedTotal += fetched.count
                let current = (try? context.fetch(FetchDescriptor<MailAccount>())) ?? []
                current.first { $0.id == account.id }?.lastSync = Date()
            } catch is CancellationError {
                errors.append("\(account.name)：本次刷新被中断，已保留上次邮件")
                logger.notice("Mail refresh interrupted; previous messages retained")
            } catch {
                errors.append("\(account.name)：\(error.localizedDescription)")
                logger.error("Mail fetch failed (\(String(describing: type(of: error)), privacy: .public)); previous messages retained")
            }
        }
        try? context.save()

        // AI 只补"未定级"的新邮件;已判级别与手动标定不动(稳定重点,也省 Token)
        let map = decisions
        let undecided = mails
            .filter { $0.level == "unset" && !($0.pinned) }
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
            .prefix(40)
        if !undecided.isEmpty {
            statusText = "正在 AI 筛选 \(undecided.count) 封新邮件…"
            let inputs = undecided.enumerated().map { index, mail in
                MailClassifyInput(id: index, from: displaySender(mail), subject: mail.subject, snippet: mail.snippet)
            }
            do {
                let results = try await AIService.shared.classifyEmails(inputs)
                for result in results where undecided.indices.contains(result.id) {
                    let mail = undecided[result.id]
                    guard !mail.pinned else { continue }
                    guard ["focus", "normal", "ignore"].contains(result.level) else { continue }
                    mail.level = result.level
                    mail.reason = result.reason
                }
                try? context.save()
                statusText = nil
                logger.notice("AI classification applied; new=\(undecided.count, privacy: .public)")
            } catch is CancellationError {
                statusText = "AI 筛选已中断，保留本地重点与已收取邮件"
            } catch {
                statusText = "AI 筛选暂不可用，已用本地规则显示重点：\(error.localizedDescription)"
                logger.notice("AI classification unavailable; local focus rules retained")
            }
        }
        if !errors.isEmpty {
            let message = errors.joined(separator: "；")
            statusText = [statusText, message].compactMap { $0 }.joined(separator: "；")
        } else if fetchedTotal == 0 && successful.count == snapshot.count {
            statusText = "最近 5 天没有新邮件"
        }
        logger.notice("Mail refresh completed; fetched=\(fetchedTotal, privacy: .public) known=\(mails.count, privacy: .public)")
    }
}
