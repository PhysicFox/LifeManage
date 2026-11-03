import SwiftUI
import Charts
import HealthKit

// MARK: - 运动主页

struct HealthView: View {
    @ObservedObject private var health = HealthKitService.shared
    @AppStorage(PrefKeys.hkRequested) private var hkRequested = false


    var body: some View {
        NavigationStack {
            ActivitySectionView()
            .background(Color(.systemGroupedBackground))
            .navigationTitle("运动")
            .task {
                guard hkRequested == false else { return }
                hkRequested = true
                await health.requestAuthorization()
            }
        }
    }
}

// MARK: - 运动板块

struct ActivitySectionView: View {
    @State private var days = 7
    @State private var activityDays: [ActivityDay] = []
    @State private var workouts: [WorkoutItem] = []
    @State private var steps: [DayMetric] = []
    @State private var loading = false
    @State private var lastLoaded = Date.distantPast

    private var start: Date { Calendar.current.startOfDay(for: Date()).addingDays(-(days - 1)) }

    private var today: ActivityDay? { activityDays.first { Calendar.current.isDateInToday($0.date) } }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                WorkoutOverviewCard()
                Picker("范围", selection: $days) {
                    Text("近7天").tag(7)
                    Text("近30天").tag(30)
                    Text("近90天").tag(90)
                }
                .pickerStyle(.segmented)
                .onChange(of: days) { _, _ in
                    Task { await load() }
                }

                if loading && activityDays.isEmpty {
                    ProgressView().padding(.top, 60)
                }

                ringsCard

                energyChartCard
                exerciseChartCard
                stepsChartCard

                if !workouts.isEmpty {
                    workoutsCard
                }
            }
            .padding(16)
            .padding(.bottom, 30)
        }
        .task {
            // 2 分钟内重复进入不重复拉取(切 Tab 回来直接用缓存)
            if Date().timeIntervalSince(lastLoaded) > 120 {
                await load()
            }
        }
        .refreshable { await load() }
        .onReceive(HealthKitService.shared.$isAuthorized) { authorized in
            if authorized { Task { await load() } }
        }
    }

    // MARK: 圆环卡

    private var ringsCard: some View {
        HStack(spacing: 18) {
            ZStack {
                RingView(progress: progress(today?.activeKcal, today?.moveGoalKcal), color: Theme.move, lineWidth: 12, size: 130).zIndex(3)
                RingView(progress: progress(today?.exerciseMinutes, today?.exerciseGoalMinutes), color: Theme.exercise, lineWidth: 12, size: 104).zIndex(2)
                RingView(progress: progress(today?.standHours, today?.standGoalHours), color: Theme.stand, lineWidth: 12, size: 78).zIndex(1)
            }
            .frame(width: 130, height: 130)

            VStack(alignment: .leading, spacing: 10) {
                ringLegend(Theme.move, "活动能量", "\(String(format: "%.0f", today?.activeKcal ?? 0))/\(String(format: "%.0f", today?.moveGoalKcal ?? 0)) 千卡")
                ringLegend(Theme.exercise, "锻炼时长", "\(String(format: "%.0f", today?.exerciseMinutes ?? 0))/\(String(format: "%.0f", today?.exerciseGoalMinutes ?? 0)) 分钟")
                ringLegend(Theme.stand, "站立小时", "\(String(format: "%.0f", today?.standHours ?? 0))/\(String(format: "%.0f", today?.standGoalHours ?? 0)) 小时")
            }
        }
        .cardStyle()
    }

    private func ringLegend(_ color: Color, _ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(title).font(.caption).foregroundStyle(.secondary)
            }
            Text(value)
                .font(.subheadline.bold())
                .monospacedDigit()
        }
    }

    private func progress(_ value: Double?, _ goal: Double?) -> Double {
        guard let goal, goal > 0 else { return 0 }
        return (value ?? 0) / goal
    }

    // MARK: 图表卡

    private var energyChartCard: some View {
        chartCard(title: "活动能量(千卡/天)", icon: "flame.fill") {
            BarChartView(data: activityDays.map { DayMetric(date: $0.date, value: $0.activeKcal) },
                         color: Theme.move)
        }
    }

    private var exerciseChartCard: some View {
        chartCard(title: "锻炼时长(分钟/天)", icon: "figure.run") {
            BarChartView(data: activityDays.map { DayMetric(date: $0.date, value: $0.exerciseMinutes) },
                         color: Theme.exercise)
        }
    }

    private var stepsChartCard: some View {
        chartCard(title: "步数(步/天)", icon: "shoeprints.fill") {
            BarChartView(data: steps, color: .accentColor)
        }
    }

    private func chartCard<Content: View>(title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon)
                .font(.headline)
            content()
        }
        .cardStyle()
    }

    // MARK: 锻炼列表

    private var workoutsCard: some View {
        let shown = Array(workouts.prefix(10))
        return VStack(alignment: .leading, spacing: 10) {
            Label("最近锻炼", systemImage: "figure.run")
                .font(.headline)
            ForEach(shown) { workout in
                NavigationLink { WorkoutDetailView(workout: workout) } label: { WorkoutRow(workout: workout) }
                    .buttonStyle(.plain)
            }
            if workouts.count > shown.count {
                Text("已显示最近 10 条,共 \(workouts.count) 条")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .cardStyle()
    }

    private func load() async {
        loading = true
        lastLoaded = Date()
        defer {
            loading = false
            NotificationCenter.default.post(name: .workoutsShouldRefresh, object: nil)
        }
        let hk = HealthKitService.shared
        let end = Date()
        // 三路查询并行
        async let actQ = hk.activitySummaries(from: start, to: end)
        async let stepsQ = hk.dailySum(type: .stepCount, unit: .count(), from: start, to: end)
        async let workoutsQ = hk.workouts(from: start, to: end)

        if let act = try? await actQ { activityDays = act }
        if let st = try? await stepsQ { steps = st }
        if let wo = try? await workoutsQ { workouts = wo }
    }
}

// MARK: - 通用柱状图

struct BarChartView: View {
    let data: [DayMetric]
    let color: Color

    var body: some View {
        Chart(data) { metric in
            BarMark(
                x: .value("日期", metric.date, unit: .day),
                y: .value("值", metric.value)
            )
            .foregroundStyle(color.gradient)
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                AxisValueLabel(format: .dateTime.month(.defaultDigits).day())
            }
        }
        .frame(height: 180)
    }
}

