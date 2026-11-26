import SwiftUI

struct MacroTargetsEditor: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(PrefKeys.nutritionRevision) private var revision = 0
    @State private var custom = false
    @State private var protein = ""
    @State private var carbs = ""
    @State private var fat = ""
    @State private var loaded = false

    private var values: [Double]? {
        let numbers = [protein, carbs, fat].compactMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return numbers.count == 3 && numbers.allSatisfy { $0.isFinite && $0 >= 0 } ? numbers : nil
    }
    var body: some View {
        Form {
            Section {
                Toggle("自定义每日营养目标", isOn: $custom)
                    .accessibilityIdentifier("customMacrosToggle")
            } footer: {
                Text("关闭后按热量目标自动分配：蛋白质 25%、碳水 50%、脂肪 25%。")
            }
            if custom {
                Section("每日目标（克）") {
                    input("蛋白质", text: $protein, id: "proteinTargetInput")
                    input("碳水化合物", text: $carbs, id: "carbsTargetInput")
                    input("脂肪", text: $fat, id: "fatTargetInput")
                }
                if let values {
                    Section {
                        LabeledContent("折算热量", value: "\((values[0] * 4 + values[1] * 4 + values[2] * 9).kcalText) 千卡/天")
                        Text("按蛋白质、碳水每克 4 千卡，脂肪每克 9 千卡折算。营养素目标独立保存，不会自动修改你的摄入热量目标。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    Text("请填写 0 或更大的有效克数。可填写小数。")
                        .font(.footnote).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("每日营养成分目标")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) {
            Button("保存") { save() }.disabled(custom && values == nil)
        } }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            let ud = UserDefaults.standard
            custom = ud.bool(forKey: PrefKeys.customMacrosEnabled)
            let automatic = NutritionEngine.macroTargets(for: NutritionEngine.summarize(meals: [], basalHK: nil, activeHK: nil).targetKcal)
            protein = ((ud.object(forKey: PrefKeys.proteinTarget) as? Double) ?? automatic.protein).smartText
            carbs = ((ud.object(forKey: PrefKeys.carbsTarget) as? Double) ?? automatic.carbs).smartText
            fat = ((ud.object(forKey: PrefKeys.fatTarget) as? Double) ?? automatic.fat).smartText
        }
    }
    private func input(_ title: String, text: Binding<String>, id: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("克/天", text: text).keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing).frame(width: 110).accessibilityIdentifier(id)
            Text("克/天").font(.caption).foregroundStyle(.secondary)
        }
    }
    private func save() {
        let ud = UserDefaults.standard
        if let values {
            ud.set(values[0], forKey: PrefKeys.proteinTarget)
            ud.set(values[1], forKey: PrefKeys.carbsTarget)
            ud.set(values[2], forKey: PrefKeys.fatTarget)
        }
        ud.set(custom, forKey: PrefKeys.customMacrosEnabled)
        revision += 1
        dismiss()
    }
}

struct BasalMetabolismEditor: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(PrefKeys.nutritionRevision) private var revision = 0
    @State private var source = 0
    @State private var measured = ""
    @State private var measuredAt = Date()
    @State private var loaded = false
    private var value: Double? {
        guard let n = Double(measured.trimmingCharacters(in: .whitespacesAndNewlines)), n.isFinite, n > 0 else { return nil }
        return n
    }
    var body: some View {
        Form {
            Section("基础代谢来源") {
                Picker("使用来源", selection: $source) {
                    Text("健康 App 静息能量").tag(0)
                    Text("按个人资料计算").tag(1)
                    Text("医院实测数值").tag(2)
                }
                .accessibilityIdentifier("bmrSourcePicker")
            }
            if source == 2 {
                Section {
                    HStack {
                        Text("实测基础代谢")
                        Spacer()
                        TextField("报告数值", text: $measured).keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing).frame(width: 110)
                            .accessibilityIdentifier("measuredBMRInput")
                        Text("千卡/天").font(.caption).foregroundStyle(.secondary)
                    }
                    DatePicker("测量日期", selection: $measuredAt, in: ...Date(), displayedComponents: .date)
                } footer: {
                    Text("填写体脂报告中的基础代谢（BMR），单位为 kcal/天；不是每日总消耗。选择后将优先使用此数值，不会被 Watch 静息能量覆盖，也不会写入系统健康 App。")
                }
                if value == nil {
                    Text("请填写大于 0 的有效数值。")
                        .font(.footnote).foregroundStyle(.red)
                }
            }
            Section {
                LabeledContent("公式计算参考", value: "\(NutritionEngine.currentBMRFormula.kcalText) 千卡/天")
                Text(source == 0
                     ? "健康来源使用当天截至目前已同步的静息能量；没有数据时回退到个人资料公式。"
                     : "医院实测和公式计算均为全天基础代谢参考，与已同步的活动能量相加。首页会标注全天参考，避免当作当前实际消耗。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("基础代谢设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) {
            Button("保存") { save() }.disabled(source == 2 && value == nil)
        } }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            let ud = UserDefaults.standard
            source = ud.integer(forKey: PrefKeys.bmrSource)
            if let n = ud.object(forKey: PrefKeys.measuredBMR) as? Double { measured = n.smartText }
            if let date = ud.object(forKey: PrefKeys.measuredBMRDate) as? Date { measuredAt = min(date, Date()) }
        }
    }
    private func save() {
        let ud = UserDefaults.standard
        if let value { ud.set(value, forKey: PrefKeys.measuredBMR) }
        ud.set(measuredAt, forKey: PrefKeys.measuredBMRDate)
        ud.set(source, forKey: PrefKeys.bmrSource)
        revision += 1
        dismiss()
    }
}

/// 热量估算提示词编辑器：分析规则可编辑，输出 JSON 行由 App 固定追加。
struct MealPromptEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var mode = 0              // 0 = 餐前单图, 1 = 餐前餐后对比
    @State private var text = ""
    private var key: String { mode == 0 ? MealAnalysisPrompt.singleKey : MealAnalysisPrompt.comparisonKey }
    private var defaultBody: String { mode == 0 ? MealAnalysisPrompt.defaultSingle : MealAnalysisPrompt.defaultComparison }

    var body: some View {
        Form {
            Section {
                Picker("适用场景", selection: $mode) {
                    Text("餐前单图").tag(0)
                    Text("餐前餐后对比").tag(1)
                }
                .pickerStyle(.segmented)
                .onChange(of: mode) { _ in load() }
            }
            Section {
                TextEditor(text: $text)
                    .frame(minHeight: 220)
                    .font(.callout)
                    .accessibilityIdentifier("mealPromptEditor")
                HStack {
                    Button("恢复默认") {
                        MealAnalysisPrompt.reset(forKey: key)
                        load()
                    }
                    Spacer()
                    Button("保存") {
                        MealAnalysisPrompt.save(text, forKey: key)
                        dismiss()
                    }
                }
            } footer: {
                Text("只编辑分析规则；「只输出 JSON…」输出格式行由 App 固定追加，保证结果可解析，改坏了随时可恢复默认。觉得估算偏低，可在规则里加入「宁高勿低」「按中式烹饪足量估算用油」等表述。修改对之后的估算立即生效，不影响已保存的餐食。")
            }
            Section("当前完整提示词预览") {
                Text(mode == 0 ? MealAnalysisPrompt.activeSingle : MealAnalysisPrompt.activeComparison)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .navigationTitle("热量估算提示词")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { load() }
    }

    private func load() {
        text = MealAnalysisPrompt.storedBody(forKey: key) ?? defaultBody
    }
}
