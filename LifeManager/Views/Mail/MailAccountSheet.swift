import SwiftUI
import SwiftData

// MARK: - 添加/编辑邮箱账号

struct MailAccountSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    var editing: MailAccount?
    var onSaved: () -> Void = {}

    @State private var provider: MailProvider = .custom
    @State private var displayName = ""
    @State private var email = ""
    @State private var host = ""
    @State private var port = 993
    @State private var password = ""
    @State private var testing = false
    @State private var testResult: String?
    @State private var loaded = false
    @State private var testTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section("服务商") {
                    Picker("类型", selection: $provider) {
                        ForEach(MailProvider.allCases, id: \.self) { p in
                            Text(p.displayName).tag(p)
                        }
                    }
                    .onChange(of: provider) { _, newValue in
                        host = newValue.defaultHost
                        port = newValue.defaultPort
                    }
                }

                Section("账号信息") {
                    TextField("邮箱地址(如 zhangsan@stu.xxx.edu.cn)", text: $email)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.emailAddress)
                        .autocorrectionDisabled()
                    TextField("备注名(如 学校邮箱)", text: $displayName)
                    if provider == .custom {
                        TextField("IMAP 服务器(如 imap.xxx.edu.cn)", text: $host)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        HStack {
                            Text("端口")
                            Spacer()
                            TextField("993", value: $port, format: .number.grouping(.never))
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 70)
                        }
                    } else {
                        HStack {
                            Text("IMAP 服务器")
                            Spacer()
                            Text(host.isEmpty ? provider.defaultHost : host)
                                .foregroundStyle(.secondary)
                        }
                    }
                    SecureField(provider == .outlook ? "邮箱密码" : "授权码 / 邮箱密码", text: $password)
                        .textInputAutocapitalization(.never)
                }

                Section {
                    Text(provider.guide)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("如何获取授权码/服务器")
                }

                Section {
                    Button {
                        test()
                    } label: {
                        HStack {
                            if testing { ProgressView() }
                            Text("测试连接")
                        }
                    }
                    .disabled(testing || !canSave)
                    if let testResult {
                        Text(testResult)
                            .font(.footnote)
                            .foregroundStyle(testResult.hasPrefix("✓") ? Theme.deficitGood : .red)
                    }
                } footer: {
                    Text("密码/授权码只保存在本机钥匙串,不会上传。App 只上传「发件人+主题+摘要」给 AI 做重点筛选。")
                }

                if editing != nil {
                    Section {
                        Button("删除此账号", role: .destructive) { deleteAccount() }
                    }
                }
            }
            .navigationTitle(editing == nil ? "添加邮箱" : "编辑邮箱")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                        .disabled(!canSave || testing)
                }
            }
            .onAppear(perform: loadEditing)
            .onDisappear { testTask?.cancel() }
        }
    }

    private var canSave: Bool {
        !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
            && (1...65535).contains(port)
            && !(provider == .custom && host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func loadEditing() {
        guard !loaded else { return }
        loaded = true
        guard let account = editing else {
            host = provider.defaultHost
            port = provider.defaultPort
            return
        }
        provider = account.provider
        displayName = account.displayName
        email = account.email
        host = account.host
        port = account.port
        password = Keychain.loadMailSecret(for: account.id)
    }

    private var configForTest: IMAPAccountConfig? {
        let trimmedHost = provider == .custom ? host.trimmingCharacters(in: .whitespacesAndNewlines) : (host.isEmpty ? provider.defaultHost : host)
        guard !trimmedHost.isEmpty else { return nil }
        return IMAPAccountConfig(
            host: trimmedHost,
            port: port,
            username: email.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password
        )
    }

    private func test() {
        guard let config = configForTest else { return }
        testing = true
        testResult = nil
        testTask?.cancel()
        testTask = Task {
            let client = IMAPClient(
                config: config,
                accountID: editing?.id ?? UUID(),
                accountName: displayName
            )
            do {
                try await client.verify()
                await MainActor.run {
                    testResult = "✓ 连接成功,可保存"
                }
            } catch is CancellationError {
                // 关闭编辑页取消测试，无需把取消当成账号错误。
            } catch {
                await MainActor.run { testResult = "✗ \(error.localizedDescription)" }
            }
            await MainActor.run { testing = false }
        }
    }

    private func save() {
        let account = editing ?? MailAccount()
        account.provider = provider
        account.displayName = displayName.isEmpty ? provider.displayName : displayName
        account.email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        account.host = provider == .custom ? host.trimmingCharacters(in: .whitespacesAndNewlines) : (host.isEmpty ? provider.defaultHost : host)
        account.port = port
        account.isActive = true
        if editing == nil {
            context.insert(account)
        }
        try? context.save()
        Keychain.saveMailSecret(password, for: account.id)
        onSaved()
        dismiss()
    }

    private func deleteAccount() {
        guard let account = editing else { return }
        Keychain.deleteMailSecret(for: account.id)
        context.delete(account)
        try? context.save()
        onSaved()
        dismiss()
    }
}
