import SwiftUI
import Charts
import HealthKit

enum WorkoutPeriod: String, CaseIterable, Identifiable {
    case week = "本周", month = "本月"
    var id: String { rawValue }
    func interval(containing date: Date, calendar: Calendar = .current) -> DateInterval {
        if self == .month { return calendar.dateInterval(of: .month, for: date)! }
        let weekday = (calendar.component(.weekday, from: date) + 5) % 7
        let start = calendar.date(byAdding: .day, value: -weekday, to: calendar.startOfDay(for: date))!
        return DateInterval(start: start, end: calendar.date(byAdding: .day, value: 7, to: start)!)
    }
}

struct WorkoutTotals {
    let workouts: [WorkoutItem]
    var count: Int { workouts.count }
    var days: Int { Set(workouts.map { Calendar.current.startOfDay(for: $0.start) }).count }
    var minutes: Double { workouts.reduce(0) { $0 + $1.durationMinutes } }
    var kcal: Double { workouts.reduce(0) { $0 + $1.kcal } }
    var distance: Double { workouts.reduce(0) { $0 + ($1.distanceKm ?? 0) } }
}

/// 可复用在首页和运动页，优先回答这周/这个月练了多少。
struct WorkoutOverviewCard: View {
    @State private var period = WorkoutPeriod.week
    @State private var workouts: [WorkoutItem] = []
    @State private var loading = true
    @State private var error: String?
    @State private var lastLoaded = Date.distantPast
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(PrefKeys.hkRequested) private var requested = false

    private var selected: [WorkoutItem] {
        let range = period.interval(containing: Date())
        return workouts.filter { $0.start >= range.start && $0.start < range.end }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("锻炼回顾", systemImage: "figure.strengthtraining.traditional")
                .font(.headline)
            Picker("锻炼统计周期", selection: $period) {
                ForEach(WorkoutPeriod.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            NavigationLink {
                WorkoutHistoryView(initialPeriod: period)
            } label: {
                VStack(alignment: .leading, spacing: 12) {
                    if loading { ProgressView("读取锻炼记录…") }
                    WorkoutTotalsGrid(totals: WorkoutTotals(workouts: selected))
                    HStack {
                        Text("查看每次锻炼").font(.subheadline.weight(.medium))
                        Spacer()
                        Image(systemName: "arrow.up.right")
                    }
                    .foregroundStyle(Color.accentColor)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("workoutHistoryLink")
            Text(error ?? (selected.isEmpty && !loading
                 ? "未读取到该周期的锻炼。请确认健康中的锻炼读取权限与手表同步。"
                 : "本周从周一开始；本月按自然月统计。来源：苹果健康中的锻炼记录。"))
                .font(.caption).foregroundStyle(.secondary)
        }
        .cardStyle()
        .task(id: requested) { await load() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && Date().timeIntervalSince(lastLoaded) > 60 { Task { await load() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .workoutsShouldRefresh)) { _ in Task { await load() } }
    }
    private func load() async {
        guard requested else { loading = false; return }
        loading = true
        defer { loading = false }
        do {
            let now = Date()
            let start = min(WorkoutPeriod.week.interval(containing: now).start, WorkoutPeriod.month.interval(containing: now).start)
            workouts = try await HealthKitService.shared.workouts(from: start, to: now)
            error = nil
            lastLoaded = now
        } catch { self.error = "读取失败：\(error.localizedDescription)" }
    }
}

extension Notification.Name {
    static let workoutsShouldRefresh = Notification.Name("mydays.workoutsShouldRefresh")
}

struct WorkoutTotalsGrid: View {
    let totals: WorkoutTotals
    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 12) {
            value("锻炼次数", "\(totals.count)", "次", "figure.run", .accentColor)
            value("累计时长", totals.minutes.kcalText, "分钟", "clock", .accentColor)
            value("锻炼天数", "\(totals.days)", "天", "calendar", .accentColor)
            value("活动消耗", totals.kcal.kcalText, "千卡", "flame", Theme.move)
        }
    }
    private func value(_ title: String, _ number: String, _ unit: String, _ icon: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon).font(.caption).foregroundStyle(.secondary)
            (Text(number).font(.title2.bold()) + Text(" " + unit).font(.caption))
                .foregroundStyle(color).monospacedDigit().minimumScaleFactor(0.7)
        }
    }
}

struct WorkoutHistoryView: View {
    init(initialPeriod: WorkoutPeriod = .week) { _period = State(initialValue: initialPeriod) }
    @State private var period: WorkoutPeriod
    @State private var anchor = Date()
    @State private var workouts: [WorkoutItem] = []
    @State private var loading = false
    @State private var error: String?
    private var range: DateInterval { period.interval(containing: anchor) }
    private var loadKey: String { "\(period.rawValue)-\(range.start.timeIntervalSince1970)" }
    var body: some View {
        List {
            Section {
                Picker("统计周期", selection: $period) {
                    ForEach(WorkoutPeriod.allCases) { Text($0 == .week ? "按周" : "按月").tag($0) }
                }.pickerStyle(.segmented)
                HStack {
                    Button { move(-1) } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel("上一个周期")
                    Spacer()
                    Text("\(range.start.formatted(.dateTime.month().day())) — \(range.end.addingTimeInterval(-1).formatted(.dateTime.month().day()))")
                        .font(.subheadline.monospacedDigit())
                    Spacer()
                    Button { move(1) } label: { Image(systemName: "chevron.right") }
                        .disabled(range.end > Date()).accessibilityLabel("下一个周期")
                }.buttonStyle(.borderless)
                WorkoutTotalsGrid(totals: WorkoutTotals(workouts: workouts)).padding(.vertical, 8)
            }
            Section("每次锻炼") {
                if loading { ProgressView("正在读取…") }
                if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button("重试") { Task { await load() } }
                } else if workouts.isEmpty && !loading {
                    Text("本周期暂无可读取的锻炼。请在系统健康 App 中检查 MyDays 的锻炼读取权限，并等待 Apple Watch 同步。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(workouts) { workout in
                    NavigationLink { WorkoutDetailView(workout: workout) } label: { WorkoutRow(workout: workout) }
                }
            }
            Section {
                Text("读取与苹果「健身」App 共用的 HealthKit 锻炼记录，包括 Apple Watch 与其他已同步来源。锻炼时长取每条记录的实际运动时长，不等同于活动环的锻炼分钟。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("锻炼记录")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: loadKey) { await load() }
        .refreshable { await load() }
    }
    private func move(_ direction: Int) {
        anchor = Calendar.current.date(byAdding: period == .week ? .day : .month,
                                       value: period == .week ? direction * 7 : direction, to: range.start) ?? anchor
    }
    private func load() async {
        let requestedRange = range
        let key = loadKey
        loading = true
        error = nil
        workouts = []
        do {
            let result = try await HealthKitService.shared.workouts(from: requestedRange.start, to: min(requestedRange.end, Date()))
            guard key == loadKey, !Task.isCancelled else { return }
            workouts = result
        } catch {
            guard key == loadKey, !Task.isCancelled else { return }
            self.error = "读取锻炼失败：\(error.localizedDescription)"
        }
        if key == loadKey { loading = false }
    }
}

struct WorkoutRow: View {
    let workout: WorkoutItem
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "figure.run").font(.title2).foregroundStyle(Color.accentColor)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text(workout.name).font(.subheadline.weight(.semibold))
                Text(workout.start.formatted(.dateTime.month().day().hour().minute()))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text("\(workout.durationMinutes.kcalText) 分钟").font(.subheadline.monospacedDigit())
                Text("\(workout.kcal.kcalText) 千卡").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 4)
    }
}

struct WorkoutDetailView: View {
    let workout: WorkoutItem
    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(workout.name).font(.largeTitle.bold())
                    Text(workout.start.formatted(.dateTime.year().month().day().weekday()))
                        .foregroundStyle(.secondary)
                    Text("\(workout.start.asTimeString) — \(workout.end.asTimeString)")
                        .font(.subheadline.monospacedDigit())
                }.padding(.vertical, 8)
            }
            Section("本次锻炼") {
                LabeledContent("运动时长", value: "\(workout.durationMinutes.smartText) 分钟")
                LabeledContent("活动消耗", value: "\(workout.kcal.kcalText) 千卡")
                if let distance = workout.distanceKm {
                    LabeledContent("距离", value: "\(String(format: "%.2f", distance)) 公里")
                }
                if let pace = workout.paceText { LabeledContent("平均配速", value: pace) }
                if workout.activityType == .cycling, let distance = workout.distanceKm, workout.durationMinutes > 0 {
                    LabeledContent("平均速度", value: "\(String(format: "%.1f", distance * 60 / workout.durationMinutes)) 公里/小时")
                }
                if let meters = workout.elevationMeters { LabeledContent("累计爬升", value: "\(meters.kcalText) 米") }
                if let indoor = workout.indoor { LabeledContent("场地", value: indoor ? "室内" : "室外") }
            }
            Section("记录来源") {
                LabeledContent("来源 App", value: workout.source)
                if let device = workout.device { LabeledContent("设备", value: device) }
                Text("仅展示原记录可读取的项目。暂停时间、采样方式和四舍五入可能使数值与健身 App 略有差异。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("锻炼详情").navigationBarTitleDisplayMode(.inline)

    }
}
