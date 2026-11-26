import SwiftUI
import SwiftData
import HealthKit

// MARK: - 设置

struct SettingsView: View {
    @Environment(\.modelContext) private var context
    @ObservedObject private var health = HealthKitService.shared

    // 个人资料
    @AppStorage(PrefKeys.sex) private var sex = UserSex.other.rawValue
    @AppStorage(PrefKeys.birthYear) private var birthYear = 2000
    @AppStorage(PrefKeys.heightCm) private var heightCm = 170.0
    @AppStorage(PrefKeys.weightKg) private var weightKg = 60.0
    @AppStorage(PrefKeys.activityLevel) private var activityLevel = ActivityLevel.light.rawValue

    // 营养目标
    @AppStorage(PrefKeys.goal) private var goal = NutritionGoal.maintain.rawValue
    @AppStorage(PrefKeys.customTargetEnabled) private var customTargetEnabled = false
    @AppStorage(PrefKeys.customTargetKcal) private var customTargetKcal = 2000.0
    @AppStorage(PrefKeys.bmrSource) private var bmrSource = 0

    // AI
    @AppStorage("ai.provider") private var providerRaw = AIProvider.zhipu.rawValue
    @State private var visionModel = ""
    @State private var textModel = ""
    @State private var apiKey = ""
    @State private var showKey = false
    @State private var testing = false
    @State private var testResult: String?


    var body: some View {
        NavigationStack {
            Form {
                profileSection
                nutritionSection
                aiSection
                medicationLink
                healthSection
                Section("存储") {
                    NavigationLink { StorageSettingsView() } label: { Label("存储与缓存", systemImage: "internaldrive") }
                }
                aboutSection
            }
            .navigationTitle("设置")
            .onDisappear { try? EnergyReferenceStore.capture(context: context) }
            .onAppear {
                loadAISettings()

            }
        }
    }

    // MARK: 个人资料

    private var profileSection: some View {
        Section {
            Picker("性别", selection: $sex) {
                ForEach(UserSex.allCases, id: \.self) { s in
                    Text(s.displayName).tag(s.rawValue)
                }
            }
            Picker("出生年份", selection: $birthYear) {
                ForEach(Array(stride(from: Calendar.current.component(.year, from: Date()) - 80, through: Calendar.current.component(.year, from: Date()) - 8, by: 1)).reversed(), id: \.self) { year in
                    Text("\(year)").tag(year)
                }
            }
            HStack {
                Text("身高")
                Spacer()
                TextField("170", value: $heightCm, format: .number.precision(.fractionLength(0...1)))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 70)
                Text("cm").foregroundStyle(.secondary)
            }
            HStack {
                Text("体重")
                Spacer()
                TextField("60", value: $weightKg, format: .number.precision(.fractionLength(0...1)))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 70)
                Text("kg").foregroundStyle(.secondary)
            }
            Picker("日常活动水平", selection: $activityLevel) {
                ForEach(ActivityLevel.allCases, id: \.self) { level in
                    Text(level.displayName).tag(level.rawValue)
                }
            }
        } header: {
            Text("个人资料")
        } footer: {
            Text("用于计算公式基础代谢。可在「基础代谢设置」中改用健康数据或医院实测数值。")
        }
    }

    // MARK: 营养目标

    private var nutritionSection: some View {
        Section("营养目标") {
            Picker("目标", selection: $goal) {
                ForEach(NutritionGoal.allCases, id: \.self) { g in
                    Text(g.displayName).tag(g.rawValue)
                }
            }
            Toggle("自定义每日摄入目标", isOn: $customTargetEnabled)
            if customTargetEnabled {
                HStack {
                    Text("目标热量")
                    Spacer()
                    TextField("2000", value: $customTargetKcal, format: .number.precision(.fractionLength(0...0)))
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                    Text("千卡").foregroundStyle(.secondary)
                }
            }
            NavigationLink("每日营养成分目标") { MacroTargetsEditor() }
            NavigationLink("基础代谢设置") { BasalMetabolismEditor() }
            NavigationLink("热量估算提示词") { MealPromptEditor() }
        }
    }

    // MARK: AI 设置

    private var provider: AIProvider { AIProvider(rawValue: providerRaw) ?? .zhipu }

    private var aiSection: some View {
        Section {
            Picker("AI 服务商", selection: $providerRaw) {
                ForEach(AIProvider.allCases) { Text($0.name).tag($0.rawValue) }
            }
            .accessibilityIdentifier("aiProviderPicker")
            .disabled(testing)
            .onChange(of: providerRaw) { _, _ in loadAISettings() }
            HStack {
                Group {
                    if showKey { TextField("API Key", text: $apiKey) }
                    else { SecureField("API Key", text: $apiKey) }
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                Button { showKey.toggle() } label: {
                    Image(systemName: showKey ? "eye.slash" : "eye").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .disabled(testing)
            Button("保存 AI 设置") { _ = saveAISettings() }
                .disabled(testing)
            TextField("文本模型（日程、邮件、文字饮食）", text: $textModel)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(testing)
            TextField("视觉模型（照片、课表截图）", text: $visionModel)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(testing)
            Button("恢复默认模型") {
                textModel = provider.defaultTextModel
                visionModel = provider.defaultVisionModel
                _ = saveAISettings()
            }
            .disabled(testing)
            Button { testConnection() } label: {
                HStack {
                    if testing { ProgressView() }
                    Text("测试连接")
                }
            }
            .disabled(testing || AIService.normalizeKey(apiKey).isEmpty)
            if let testResult {
                Text(testResult).font(.footnote).foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        } header: {
            Text("AI 设置")
        } footer: {
            Text(provider == .zhipu
                 ? "在 bigmodel.cn 获取通用 API Key。Coding Plan 编程套餐与通用 API 的额度、权限不同。测试会分别检查文本和视觉模型。"
                 : "在 platform.deepseek.com 获取 API Key。默认 deepseek-flash 支持文字与图片。两家 Key 分开保存在本机钥匙串，切换后请先保存。")
        }
    }

    private func loadAISettings() {
        apiKey = Keychain.loadAIKey(for: provider)
        textModel = provider.model(vision: false)
        visionModel = provider.model(vision: true)
        testResult = nil
        showKey = false
    }

    @discardableResult
    private func saveAISettings() -> Bool {
        do {
            apiKey = AIService.normalizeKey(apiKey)
            try Keychain.saveAIKey(apiKey, for: provider)
            textModel = textModel.trimmingCharacters(in: .whitespacesAndNewlines)
            visionModel = visionModel.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(textModel, forKey: provider.textModelKey)
            UserDefaults.standard.set(visionModel, forKey: provider.visionModelKey)
            testResult = "已保存 \(provider.name) 设置"
            return true
        } catch {
            testResult = "✗ \(error.localizedDescription)"
            return false
        }
    }

    private func testConnection() {
        guard saveAISettings() else { return }
        testing = true
        testResult = "正在检查文本模型…"
        Task {
            var results: [String] = []
            do {
                _ = try await AIService.shared.testConnection()
                results.append("✓ 文本模型连接成功")
            } catch { results.append("✗ 文本：\(error.localizedDescription)") }
            do {
                _ = try await AIService.shared.testConnection(vision: true)
                results.append("✓ 视觉模型可调用（实际图片识别请在饮食或日程页尝试）")
            } catch { results.append("✗ 视觉：\(error.localizedDescription)") }
            testResult = results.joined(separator: "\n")
            testing = false
        }
    }

    // MARK: 用药

    private var medicationLink: some View {
        Section("用药管理") {
            NavigationLink {
                MedicationListView()
            } label: {
                Label("药物与提醒", systemImage: "pills.fill")
            }
        }
    }

    // MARK: 健康

    private var healthSection: some View {
        Section {
            HStack {
                Text("健康数据授权")
                Spacer()
                Text(health.isAuthorized ? "已请求" : "未请求")
                    .foregroundStyle(health.isAuthorized ? Theme.deficitGood : .secondary)
            }
            Button("重新请求健康授权") {
                Task { await health.requestAuthorization(force: true) }
            }
        } header: {
            Text("健康数据")
        } footer: {
            Text("仅从系统健康 App 读取活动圆环、锻炼、步数与热量计算需要的能量数据，不读取睡眠、心率、血氧等身体监测数据，也不写入健康 App。已请求不代表全部读取权限已开启；如没有数据，请在系统健康 App 中检查 MyDays 的数据访问权限。")
        }
    }

    // MARK: 关于

    private var aboutSection: some View {
        Section("关于 MyDays") {
            HStack {
                Text("版本")
                Spacer()
                Text("1.0").foregroundStyle(.secondary)
            }
            Text("本应用中的 AI 热量估算与营养分析仅供参考,不构成医疗建议;用药请遵医嘱。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
