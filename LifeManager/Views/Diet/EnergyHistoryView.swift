import SwiftUI
import SwiftData
import Charts
import HealthKit

struct EnergyHistoryView: View {
    @Query private var meals: [MealRecord]
    @Query(sort: \EnergySettingsRecord.effectiveAt) private var references: [EnergySettingsRecord]
    @Environment(\.modelContext) private var context
    @AppStorage(PrefKeys.nutritionRevision) private var nutritionRevision = 0
    @AppStorage(PrefKeys.hkRequested) private var healthRequested = false
    @State private var period = EnergyHistoryPeriod.week
    @State private var anchor = Date()
    @State private var basal: [Date: Double] = [:]
    @State private var active: [Date: Double] = [:]
    @State private var loading = false
    @State private var error: String?
    private var range: DateInterval { period.interval(containing: anchor) }
    private var elapsed: (start: Date, last: Date, count: Int) { period.elapsedRange(containing: anchor) }
    private var key: String { "\(period.rawValue)-\(range.start.timeIntervalSince1970)-\(elapsed.count)-\(healthRequested)" }
    private var start: Date { elapsed.start }
    private var totals: EnergyHistoryTotals { EnergyHistoryTotals(days: history) }
    private var isCurrent: Bool { range.start == period.interval(containing: Date()).start }
    private var periodTitle: String {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN")
        if period == .month { f.dateFormat = "yyyy年M月"; return f.string(from: range.start) }
        f.dateFormat = "yyyy.MM.dd"
        if period == .day { return f.string(from: range.start) }
        return f.string(from: range.start) + " — " + f.string(from: range.end.addingTimeInterval(-1))
    }
    private var history: [EnergyHistoryDay] {
        _ = nutritionRevision
        return EnergyHistoryEngine.days(ending: elapsed.last, count: elapsed.count, meals: meals, basal: basal, active: active, references: references)
    }
    var body: some View {
        List {
            Section {
                Picker("历史单位", selection: $period) {
                    ForEach(EnergyHistoryPeriod.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).accessibilityIdentifier("energyHistoryPeriod")
                HStack {
                    Button { anchor = period.moved(from: anchor, by: -1) } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel(period.previousTitle).accessibilityIdentifier("energyHistoryEarlier")
                    Spacer()
                    Text(periodTitle).font(.subheadline.monospacedDigit()).multilineTextAlignment(.center)
                        .accessibilityIdentifier("energyHistoryPeriodTitle")
                    Spacer()
                    Button { anchor = period.moved(from: anchor, by: 1) } label: { Image(systemName: "chevron.right") }
                        .disabled(isCurrent).accessibilityLabel(period.nextTitle).accessibilityIdentifier("energyHistoryLater")
                }.buttonStyle(.borderless)
                HStack {
                    DatePicker(period == .day ? "选择日期" : (period == .week ? "选择所在周" : "选择所在月"), selection: $anchor, in: ...Date(), displayedComponents: .date)
                        .accessibilityIdentifier("energyHistoryAnchor")
                    Button(period.currentTitle) { anchor = Date() }.buttonStyle(.borderless).accessibilityIdentifier("energyHistoryCurrent")
                }
                if isCurrent { Text(period == .day ? "今日进行中，差额随记录和同步更新。" : "\(period.currentTitle)汇总截至今天，包含仍在进行中的今日；未来日期不计入。") .font(.caption).foregroundStyle(.secondary) }
                if loading { ProgressView("读取历史能量…") }
                if let error { Text(error).font(.caption).foregroundStyle(.orange) }
            }
            Section(period == .day ? "当日概况" : "所选\(period == .week ? "周" : "月")汇总") {
                LabeledContent("已记录日期摄入", value: totals.included.isEmpty ? "—" : "\(totals.intake.kcalText) 千卡")
                LabeledContent("对应日期消耗", value: totals.included.isEmpty ? "—" : "\(totals.burn.kcalText) 千卡")
                LabeledContent(totals.status, value: totals.gap.map { abs($0).kcalText + " 千卡" } ?? "—")
                    .font(.headline).accessibilityIdentifier("energyPeriodBalance")
                Text("已记录且可计算 \(totals.included.count) / \(history.count) 天；摄入、消耗和差额仅汇总这些相同日期，缺失日期不补 0。")
                    .font(.caption).foregroundStyle(.secondary)
                if history.contains(where: { $0.estimated || $0.reconstructed || $0.basalSource == "医院实测全天参考" }) {
                    Text("包含估算或参考值，具体来源请查看逐日明细。").font(.caption).foregroundStyle(.orange)
                }
            }
            if period != .day {
            Section("已记录的每日差额") {
                Chart {
                    ForEach(history.filter { $0.gap != nil }) { day in
                        BarMark(x: .value("日期", day.date, unit: .day), y: .value("缺口／盈余", day.gap!))
                            .foregroundStyle(day.gap! >= 0 ? Theme.deficitGood : Theme.surplusBad)
                    }
                    RuleMark(y: .value("平衡", 0)).foregroundStyle(.secondary)
                }
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) { _ in AxisValueLabel(format: .dateTime.month().day()) } }
                .frame(height: 190)
                Text("正值为缺口，负值为盈余。无摄入记录的日子不画成 0，也不计算缺口。今日仍在进行中；漏记餐食会使缺口偏大。")
                    .font(.caption).foregroundStyle(.secondary)
                let completed = history.filter { !Calendar.current.isDateInToday($0.date) && $0.gap != nil }
                if !completed.isEmpty {
                    LabeledContent("已记录日期的平均差额", value: "\((completed.compactMap(\.gap).reduce(0, +) / Double(completed.count)).smartText) 千卡/天")
                        .font(.caption)
                    Text("仅按 \(completed.count) 个过去日期计算，仍受估算和漏记影响。").font(.caption2).foregroundStyle(.secondary)
                }
            }
            }
            Section(period == .day ? "当天明细" : "逐日明细 · \(start.asShortDateString) 起") {
                ForEach(history.reversed()) { day in
                    NavigationLink { EnergyDayDetailView(day: day, meals: meals.filter { Calendar.current.isDate($0.date, inSameDayAs: day.date) }) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(day.date.asShortDateString + (Calendar.current.isDateInToday(day.date) ? " · 今日进行中" : ""))
                                Spacer()
                                Text(day.gap.map { abs($0) < 0.5 ? "平衡" : day.status + " " + abs($0).kcalText + " 千卡" } ?? day.status)
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(day.gap == nil ? Color.secondary : (day.gap! >= 0 ? Theme.deficitGood : Theme.surplusBad))
                            }
                            Text(day.recordedMeals > 0 ? "摄入 \(day.intake.kcalText) · 消耗 \(day.totalBurn?.kcalText ?? "—") 千卡" : "没有已填写营养的餐食，暂不计算缺口")
                                .font(.caption).foregroundStyle(.secondary)
                            if day.reconstructed { Text("按当前设置回算 · 早期无设置快照").font(.caption2).foregroundStyle(.orange) }
                            else if day.estimated || day.basalSource == "医院实测全天参考" { Text(day.estimated ? "包含估算" : "含医院实测全天参考").font(.caption2).foregroundStyle(.orange) }
                        }.padding(.vertical, 3)
                    }.accessibilityIdentifier("energyHistoryDay-" + AppFormat.isoDate.string(from: day.date))
                }
            }
            Section("数据依据") {
                Text("按自然日、周一至周日、自然月查看。周期汇总仅使用已记录且可计算的相同日期，不能当作漏记日期也齐全的全天结算。缺口 = 静息消耗 + 活动消耗 − 已记录摄入。健康能量按相应日期读取；无健康数据时按当时保存的代谢设置参考计算。此功能启用前没有设置快照的日期按当前设置回算，明确标注。此后代谢设置变动会保存生效时间，历史日期不套用后来新设的值。饮食补记和健康迟到同步仍会更新历史差额。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("热量缺口历史").navigationBarTitleDisplayMode(.inline)
        .task(id: key) { await load() }
        .refreshable { await load() }
        .onChange(of: nutritionRevision) { _, _ in try? EnergyReferenceStore.capture(context: context) }
    }
    @MainActor private func load() async {
        let requestedKey = key, from = start, to = elapsed.last, count = elapsed.count
        loading = true; error = nil
        try? EnergyReferenceStore.capture(context: context)
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-uitest-energy-fixture") {
            basal = Dictionary(uniqueKeysWithValues: (0..<count).map { (from.addingDays($0), 1600.0) })
            active = Dictionary(uniqueKeysWithValues: (0..<count).map { (from.addingDays($0), 400.0) })
            loading = false; return
        }
        #endif
        guard healthRequested else { basal = [:]; active = [:]; error = "尚未请求健康能量权限，当前消耗为参考估算。"; loading = false; return }
        async let b = Self.read(.basalEnergyBurned, from: from, to: to)
        async let a = Self.read(.activeEnergyBurned, from: from, to: to)
        let results = await (b, a)
        guard requestedKey == key, !Task.isCancelled else { return }
        switch results.0 { case .success(let values): basal = values; case .failure: basal = [:] }
        switch results.1 { case .success(let values): active = values; case .failure: active = [:] }
        if case .failure = results.0 { error = "部分健康能量读取失败，缺失部分会标为参考估算，可下拉重试。" }
        if case .failure = results.1 { error = "部分健康能量读取失败，缺失部分会标为参考估算，可下拉重试。" }
        loading = false
    }
    private static func read(_ type: HKQuantityTypeIdentifier, from: Date, to: Date) async -> Result<[Date: Double], Error> {
        do {
            let values = try await HealthKitService.shared.dailySum(type: type, unit: .kilocalorie(), from: from, to: to)
            return .success(Dictionary(values.filter(\.hasSamples).map { ($0.date.startOfDay, $0.value) }, uniquingKeysWith: { _, new in new }))
        } catch { return .failure(error) }
    }
}

struct EnergyDayDetailView: View {
    let day: EnergyHistoryDay
    let meals: [MealRecord]
    var body: some View {
        List {
            Section(day.date.asShortDateString + (Calendar.current.isDateInToday(day.date) ? " · 今日进行中" : "")) {
                LabeledContent("已记录摄入", value: day.recordedMeals > 0 ? "\(day.intake.kcalText) 千卡" : "未记录")
                LabeledContent("静息消耗", value: day.basal.map { $0.kcalText + " 千卡" } ?? "未取得")
                Text(day.basalSource).font(.caption).foregroundStyle(.secondary)
                LabeledContent("活动消耗", value: day.active.map { $0.kcalText + " 千卡" } ?? "未取得")
                Text(day.activeSource).font(.caption).foregroundStyle(.secondary)
                LabeledContent("总消耗", value: day.totalBurn.map { $0.kcalText + " 千卡" } ?? "未取得")
                LabeledContent(day.status, value: day.gap.map { abs($0).kcalText + " 千卡" } ?? "暂不计算")
                if let gap = day.gap, let basal = day.basal, let active = day.active {
                    Text("\(basal.kcalText) + \(active.kcalText) − \(day.intake.kcalText) = \(gap.kcalText) 千卡（正缺口／负盈余）").font(.caption)
                }
            }
            Section("依据与完整性") {
                if day.reconstructed { Text("此日期没有当时的代谢设置快照，参考部分使用当前设置回算，不代表历史实测。") }
                else if let reference = day.referenceDate { Text("参考设置保存于：\((AppFormat.isoDate.string(from: reference) + " " + reference.asTimeString))") }
                if let measured = day.measuredAt { Text("医院实测日期：\(measured.asShortDateString)") }
                Text("\(day.recordedMeals) 餐有营养记录，\(day.draftMeals) 餐尚待补充营养。无法判断是否漏记；这只是已记录数据的差额。").font(.caption)
            }
            Section("当天饮食") {
                if meals.isEmpty { Text("无餐食记录，可到饮食页补记。") }
                ForEach(meals) { meal in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(meal.mealType.displayName + " " + meal.date.asTimeString)
                        Text(meal.items.isEmpty ? "照片草稿，待补充营养" : meal.items.map(\.name).joined(separator: "、"))
                            .font(.caption).foregroundStyle(.secondary)
                        if !meal.items.isEmpty { Text("\(meal.totalKcal.kcalText) 千卡").font(.caption) }
                    }
                }
            }
        }.navigationTitle("每日能量明细").navigationBarTitleDisplayMode(.inline)
    }
}
