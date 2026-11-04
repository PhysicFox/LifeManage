import SwiftUI
import SwiftData

// MARK: - 今日页

/// 今日总览:热量缺口、宏量营养素、用药、今日日程、活动概览
struct TodayView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var context
    @Query(sort: \MealRecord.date, order: .reverse) private var allMeals: [MealRecord]
    @Query(sort: \Medication.name) private var medications: [Medication]
    @Query(sort: \MedicationLog.actedAt, order: .reverse) private var medLogs: [MedicationLog]
    @State private var showAssistant = false
    @Query private var planCompletions: [PlanCompletion]
    @Query private var scheduleItems: [ScheduleItem]

    @ObservedObject private var health = HealthKitService.shared
    @AppStorage(PrefKeys.hkRequested) private var hkRequested = false

    @AppStorage(PrefKeys.nutritionRevision) private var nutritionRevision = 0

    @State private var basalToday: Double?
    @State private var activeToday: Double?
    @State private var ringsToday: ActivityDay?
    @State private var stepsToday: Double = 0
    @State private var lastHealthLoad = Date.distantPast

    private var todayMeals: [MealRecord] {
        allMeals.filter { Calendar.current.isDate($0.date, inSameDayAs: Date()) }
    }

    /// 有营养明细的餐食才计为"已记录"（与 EnergyHistoryEngine 口径一致）；
    /// 仅有照片无营养的草稿不算已记录摄入。
    private var recordedTodayMeals: [MealRecord] {
        todayMeals.filter { !$0.items.isEmpty }
    }

    private var summary: NutritionSummary {
        _ = nutritionRevision
        // 今天尚未结束:BMR/活动的全天估算按当日已过比例折算,避免凌晨把全天预估当作实际消耗
        let day = Calendar.current.startOfDay(for: Date())
        let progress = Date().timeIntervalSince(day) / 86400
        return NutritionEngine.summarize(meals: recordedTodayMeals, basalHK: basalToday, activeHK: activeToday, dayProgress: progress)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    scheduleCard
                    energyCard
                    WorkoutOverviewCard()
                    assistantCard
                    activityCard
                    macroCard
                    medicationCard
                    if !hkRequested {
                        healthPermissionCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 28)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(navTitle)
            .sheet(isPresented: $showAssistant) { AssistantView() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showAssistant = true } label: { Text("AI 对话").font(.subheadline.weight(.semibold)) }
                        .accessibilityIdentifier("openAssistantButton")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("设置入口")
                }
            }
            .task {
                // 2 分钟内重复进入不重复拉取
                if Date().timeIntervalSince(lastHealthLoad) > 120 {
                    await loadHealth()
                }
            }
            .refreshable { await loadHealth() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active && Date().timeIntervalSince(lastHealthLoad) > 120 {
                    Task { await loadHealth() }
                }
            }
        }
    }

    private var assistantCard: some View {
        Button { showAssistant = true } label: {
            HStack(spacing: 14) {
                Image(systemName: "bubble.left.and.bubble.right.fill").font(.title2).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text("AI 对话").font(.headline).foregroundStyle(.primary)
                    Text("和 DeepSeek 聊一聊，也能切换执行日程／用药指令").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(); Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }.cardStyle()
        }.buttonStyle(.plain).accessibilityIdentifier("assistantModule")
    }

    private var navTitle: String {
        let d = Date()
        return "\(d.asShortDateString) \(AppFormat.weekdayName(d.mondayBasedWeekday))"
    }

    // MARK: 健康授权

    private var healthPermissionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("连接苹果健康", systemImage: "heart.text.square.fill")
                .font(.headline)
                .foregroundStyle(Theme.move)
            Text("用于读取活动圆环、锻炼、步数和热量计算需要的能量数据。不读取睡眠、心率等身体监测指标。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button {
                Task {
                    hkRequested = true
                    await health.requestAuthorization()
                    await loadHealth()
                }
            } label: {
                Text("允许访问健康数据")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
        .cardStyle()
    }

    // MARK: 热量卡

    private var energyCard: some View {
        let s = summary
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("今日能量", systemImage: "flame.fill").font(.headline)
                Spacer()
                Text(s.basalMeasured ? "含实测全天参考" : (s.isEstimated ? "含全天估算" : "截至目前"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 20) {
                ZStack {
                    RingView(progress: s.intakeKcal / max(s.targetKcal, 1), color: Theme.intake, lineWidth: 11, size: 100)
                    VStack(spacing: 3) {
                        Text("已摄入").font(.caption).foregroundStyle(.secondary)
                        Text(s.intakeKcal.kcalText).font(.system(size: 25, weight: .bold, design: .rounded)).monospacedDigit()
                        Text("千卡").font(.caption2).foregroundStyle(.secondary)
                    }
                }.padding(6)
                VStack(alignment: .leading, spacing: 12) {
                    if recordedTodayMeals.isEmpty {
                        Text("尚未记录饮食").font(.subheadline).foregroundStyle(.secondary)
                        Text("记录餐食后显示缺口/盈余")
                            .font(.caption2).foregroundStyle(.tertiary)
                        Text("圆环表示摄入目标完成度")
                            .font(.caption2).foregroundStyle(.secondary)
                    } else {
                        Text(s.balanceKcal == 0 ? "热量平衡" : (s.balanceIsDeficit ? "当前缺口" : "当前盈余"))
                            .font(.subheadline).foregroundStyle(.secondary)
                        (Text(abs(s.balanceKcal).kcalText).font(.system(size: 30, weight: .bold, design: .rounded))
                         + Text(" 千卡").font(.caption))
                            .monospacedDigit().minimumScaleFactor(0.7)
                        Text("圆环表示摄入目标完成度")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            energyRow(title: "总消耗", value: s.totalBurnKcal, color: Theme.move, icon: "flame.fill")
            energyRow(title: "摄入目标", value: s.targetKcal, color: .secondary, icon: "target")
            NavigationLink { EnergyHistoryView() } label: {
                Label("查看热量缺口历史", systemImage: "chart.bar.xaxis").font(.subheadline)
            }.accessibilityIdentifier("energyHistoryLink")
            Divider()
            DisclosureGroup("热量差怎么算？") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("缺口 = 总消耗 − 已摄入；摄入超过消耗时显示盈余。")
                    Text("总消耗 = 静息 \(s.basalKcal.kcalText) + 活动 \(s.activeKcal.kcalText) = \(s.totalBurnKcal.kcalText) 千卡")
                    Text("\(s.totalBurnKcal.kcalText) − \(s.intakeKcal.kcalText) = \((-s.balanceKcal).kcalText) 千卡")
                    Text(s.basalMeasured ? "静息：你填写的医院实测全天基础代谢，优先于 Watch 数据。" : (s.basalEstimated ? "静息：按个人资料用公式估算的全天基础代谢。" : "静息：健康 App 当天截至目前已同步的静息能量。"))
                    Text(s.activeEstimated ? "活动：按全天基础代谢 ×（日常活动系数 − 1）估算。" : "活动：健康 App 当天已同步的活动能量，已包含锻炼消耗，不重复相加。")
                    Text("摄入：仅累计你在饮食页记录的餐食。漏记会使缺口偏大。摄入目标用于饮食参考，不参与缺口相减。")
                    if s.isEstimated || s.basalMeasured {
                        Text("当前包含全天参考值，不能作为截至目前的实际缺口。全天结果请在一天结束、健康数据同步且饮食记录完整后查看。")
                    } else {
                        Text("这是截至目前的记录差额，随进食、活动和健康同步变化，不是全天最终缺口。")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }
            .font(.subheadline)
        }.cardStyle()
    }

    private func energyRow(title: String, value: Double, color: Color, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(color)
                .frame(width: 18)
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            Text(String(format: "%.0f", value))
                .font(.subheadline.bold())
                .monospacedDigit()
            Text("千卡")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: 宏量营养素卡

    private var macroCard: some View {
        let s = summary
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("今日营养成分", systemImage: "chart.pie.fill").font(.headline)
                Spacer()
                NavigationLink("目标") { MacroTargetsEditor() }.font(.footnote)
                    .accessibilityLabel("自定义营养目标")
            }
            macroRow(name: "蛋白质", current: summary.protein, target: s.proteinTarget, color: Theme.protein)
            macroRow(name: "碳水", current: summary.carbs, target: s.carbsTarget, color: Theme.carbs)
            macroRow(name: "脂肪", current: summary.fat, target: s.fatTarget, color: Theme.fat)
        }
        .cardStyle()
    }

    private func macroRow(name: String, current: Double, target: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(name).font(.subheadline)
                Spacer()
                Text("\(current.smartText) / \(target.smartText) g")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(color.opacity(0.15))
                    Capsule()
                        .fill(color)
                        .frame(width: geo.size.width * min(max(target > 0 ? current / target : 0, 0), 1))
                }
            }
            .frame(height: 8)
        }
    }

    // MARK: 用药卡

    private var medicationCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("今日用药", systemImage: "pills.fill")
                    .font(.headline)
                Spacer()
                NavigationLink {
                    MedicationListView()
                } label: {
                    Text("管理")
                        .font(.footnote)
                }
            }
            if todayDoses.isEmpty {
                Text(medications.isEmpty ? "还没有添加药物,点右上角「管理」添加。" : "今天没有安排用药。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(todayDoses) { slot in
                    doseRow(slot)
                }
            }
        }
        .cardStyle()
    }

    /// 今天的所有服药时段(含已记录状态)
    private var todayDoses: [DoseSlot] {
        var slots: [DoseSlot] = []
        for med in medications where med.isScheduled(on: Date()) {
            for minutes in med.sortedTimes {
                guard let scheduled = Calendar.current.date(atMinutesFromMidnight: minutes, of: Date()) else { continue }
                let log = medLogs.first { log in
                    log.medicationID == med.id &&
                    Calendar.current.isDate(log.scheduledAt, equalTo: scheduled, toGranularity: .minute)
                }
                slots.append(DoseSlot(
                    id: "\(med.id.uuidString)-\(minutes)",
                    medID: med.id,
                    medName: med.name,
                    dosage: med.dosage,
                    scheduled: scheduled,
                    log: log
                ))
            }
        }
        return slots.sorted { $0.scheduled < $1.scheduled }
    }

    private func doseRow(_ slot: DoseSlot) -> some View {
        HStack(spacing: 10) {
            Text(slot.scheduled.asTimeString)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(slot.log == nil && slot.scheduled <= Date() ? Theme.surplusBad : .primary)
                .frame(width: 50, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(slot.medName)
                    .font(.subheadline.weight(.semibold))
                if !slot.dosage.isEmpty {
                    Text(slot.dosage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let log = slot.log {
                Label(log.taken ? "已服" : "已跳过",
                      systemImage: log.taken ? "checkmark.circle.fill" : "minus.circle")
                    .font(.caption)
                    .foregroundStyle(log.taken ? Theme.deficitGood : .secondary)
            } else {
                Button("已服") { recordDose(slot, taken: true) }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.deficitGood)
                    .controlSize(.small)
                Button("跳过") { recordDose(slot, taken: false) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }

    private func recordDose(_ slot: DoseSlot, taken: Bool) {
        let log = MedicationLog(
            medicationID: slot.medID,
            medicationName: slot.medName,
            scheduledAt: slot.scheduled,
            taken: taken,
            actedAt: Date()
        )
        context.insert(log)
        try? context.save()
    }

    // MARK: 今日日程卡

    private var todayInstances: [ScheduleInstance] {
        scheduleItems
            .compactMap { $0.instance(on: Date()) }
            .sorted { $0.start < $1.start }
    }

    private var scheduleCard: some View {
        let instances = todayInstances
        let currentOrNext = instances.filter { $0.end >= Date() }.prefix(3)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("今日日程", systemImage: "calendar")
                    .font(.headline)
                Spacer()
                NavigationLink {
                    ScheduleView()
                } label: {
                    Text("查看周历")
                        .font(.footnote)
                }
            }
            let plans = scheduleItems.filter { $0.isPlan && PlannerEngine.occurs($0, on: Date()) }
            let done = plans.filter { PlannerEngine.completed($0, on: Date(), records: planCompletions) }.count
            NavigationLink { ScheduleView(initialMode: 2) } label: {
                HStack {
                    Label("计划本", systemImage: "checklist")
                    Spacer(); Text("已完成 \(done) / \(plans.count)")
                }.font(.subheadline)
            }.accessibilityIdentifier("homePlannerLink")
            if instances.isEmpty {
                Text("今天没有定时日程，可在计划本添加当天待办。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if currentOrNext.isEmpty {
                Text("今天的日程已全部结束。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(currentOrNext)) { instance in
                    HStack(spacing: 10) {
                        if instance.item.isPlan { PlanCompletionButton(item: instance.item, date: Date()) }
                        RoundedRectangle(cornerRadius: 3)
                            .fill(instance.item.color)
                            .frame(width: 4, height: 34)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(instance.item.title)
                                .font(.subheadline.weight(.semibold))
                            Text("\(instance.start.asTimeString) - \(instance.end.asTimeString)\(instance.item.location.isEmpty ? "" : " · \(instance.item.location)")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if instance.start > Date() {
                            Text(Date().distance(to: instance.start).untilText())
                                .font(.caption2)
                                .foregroundStyle(.tint)
                        } else {
                            Text("进行中")
                                .font(.caption2)
                                .foregroundStyle(Theme.exercise)
                        }
                    }
                }
            }
        }
        .cardStyle()
    }

    // MARK: 活动概览卡

    private var activityCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("今日活动", systemImage: "figure.run").font(.headline)
                Spacer()
                Text("\(stepsToday.kcalText) 步").font(.subheadline.monospacedDigit())
            }
            HStack(spacing: 24) {
                // 同心布局，外到内依次为活动、锻炼、站立。
                ZStack {
                    RingView(progress: ringProgress(ringsToday?.activeKcal, ringsToday?.moveGoalKcal), color: Theme.move, lineWidth: 10, size: 110)
                    RingView(progress: ringProgress(ringsToday?.exerciseMinutes, ringsToday?.exerciseGoalMinutes), color: Theme.exercise, lineWidth: 10, size: 84)
                    RingView(progress: ringProgress(ringsToday?.standHours, ringsToday?.standGoalHours), color: Theme.stand, lineWidth: 10, size: 58)
                }
                .frame(width: 120, height: 120)
                .padding(10)
                .background(Color(red: 0.06, green: 0.08, blue: 0.11), in: RoundedRectangle(cornerRadius: 20))
                VStack(alignment: .leading, spacing: 12) {
                    activityLegend("活动", ringsToday?.activeKcal, ringsToday?.moveGoalKcal, "千卡", Theme.move)
                    activityLegend("锻炼", ringsToday?.exerciseMinutes, ringsToday?.exerciseGoalMinutes, "分钟", Theme.exercise)
                    activityLegend("站立", ringsToday?.standHours, ringsToday?.standGoalHours, "小时", Theme.stand)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if ringsToday == nil {
                Text("暂无今日活动环数据，请检查健康授权和手表同步。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.cardStyle()
    }

    private func activityLegend(_ title: String, _ value: Double?, _ goal: Double?, _ unit: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(title).font(.caption).foregroundStyle(.secondary)
            }
            Text("\(value?.kcalText ?? "—") / \(goal?.kcalText ?? "—") \(unit)")
                .font(.subheadline.weight(.semibold)).monospacedDigit().minimumScaleFactor(0.7)
        }
    }

    private func ringProgress(_ value: Double?, _ goal: Double?) -> Double {
        guard let goal, goal > 0 else { return 0 }
        return (value ?? 0) / goal
    }

    // MARK: 数据加载

    private func loadHealth() async {
        guard HealthKitService.isHealthAvailable else { return }
        lastHealthLoad = Date()
        if hkRequested && !health.isAuthorized {
            await health.requestAuthorization()
        }
        guard hkRequested else { return }
        let hk = HealthKitService.shared
        let day = Date()
        // 四路查询并行,今日页数据更快到位
        async let basalQ = hk.dailySum(type: .basalEnergyBurned, unit: .kilocalorie(), from: day, to: day)
        async let activeQ = hk.dailySum(type: .activeEnergyBurned, unit: .kilocalorie(), from: day, to: day)
        async let stepsQ = hk.dailySum(type: .stepCount, unit: .count(), from: day, to: day)
        async let ringsQ = hk.activitySummaries(from: day.addingDays(-1), to: day.addingDays(1))

        basalToday = (try? await basalQ)?.last(where: { $0.hasSamples })?.value
        activeToday = (try? await activeQ)?.last(where: { $0.hasSamples })?.value
        stepsToday = (try? await stepsQ)?.last?.value ?? 0
        ringsToday = (try? await ringsQ)?.first { Calendar.current.isDate($0.date, inSameDayAs: day) }
        NotificationCenter.default.post(name: .workoutsShouldRefresh, object: nil)
    }
}

// MARK: - 用药时间段

struct DoseSlot: Identifiable {
    let id: String
    let medID: UUID
    let medName: String
    let dosage: String
    let scheduled: Date
    let log: MedicationLog?
}
