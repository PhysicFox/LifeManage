import SwiftUI
import SwiftData

/// 与时间轴共用 ScheduleItem；不复制任务到第二份日程。
struct PlannerNotebookView: View {
    let date: Date
    let onEdit: (ScheduleItem) -> Void
    let onAdd: (PlanScope) -> Void
    @Query private var items: [ScheduleItem]
    @Query private var completions: [PlanCompletion]
    @State private var range = 0
    private var weekly: [ScheduleItem] {
        items.filter { $0.isPlan && $0.planScopeRaw == 1 && PlannerEngine.occurs($0, on: date) }.sorted { $0.createdAt < $1.createdAt }
    }
    private func plans(on day: Date) -> [ScheduleItem] {
        items.filter { $0.isPlan && $0.planScopeRaw == 0 && PlannerEngine.occurs($0, on: day) }.sorted {
            if $0.planHasTime != $1.planHasTime { return $0.planHasTime }
            return $0.planHasTime ? $0.startMinute < $1.startMinute : $0.createdAt < $1.createdAt
        }
    }
    private func slots(on day: Date) -> [ScheduleInstance] {
        items.compactMap { $0.instance(on: day) }.sorted { $0.start < $1.start }
    }
    private var days: [Date] { (0..<7).map { date.startOfWeek.addingDays($0) } }
    var body: some View {
        List {
            Section {
                Picker("计划范围", selection: $range) { Text("当天").tag(0); Text("本周").tag(1) }.pickerStyle(.segmented)
                Text("把工作写进清单，需要时再安排时间。定时计划与日程同步，课程也会显示在时间安排中。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if range == 0 {
                let daily = plans(on: date)
                Section {
                    progress(daily, on: date)
                    Button { onAdd(.day) } label: { Label("添加当天计划", systemImage: "plus.circle") }
                } header: { Text(date.asShortDateString + " · " + AppFormat.weekdayName(date.mondayBasedWeekday)) }
                Section("时间安排") {
                    let entries = slots(on: date)
                    if entries.isEmpty { hint("没有定时安排，可将下方待办安排到具体时间。") }
                    ForEach(entries) { entry in
                        if entry.item.isPlan { PlanNotebookRow(item: entry.item, date: date, onEdit: onEdit) }
                        else {
                            Button { onEdit(entry.item) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(entry.item.title).foregroundStyle(.primary)
                                    Text("\(entry.start.asTimeString)–\(entry.end.asTimeString) · \(entry.item.kind.displayName)").font(.caption).foregroundStyle(.secondary)
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                }
                Section("当天待办 · 未定时间") {
                    let todos = daily.filter { !$0.planHasTime }
                    if todos.isEmpty { hint("可以写“读完文献”“整理实验数据”，暂时不用决定几点做。") }
                    ForEach(todos) { PlanNotebookRow(item: $0, date: date, onEdit: onEdit) }
                }
            }
            Section {
                progress(weekly, on: date)
                ForEach(weekly) { PlanNotebookRow(item: $0, date: date, onEdit: onEdit) }
                if weekly.isEmpty { hint("写下这周需要完成的工作；确定哪天做时，编辑并改为当天计划。") }
                Button { onAdd(.week) } label: { Label("添加本周工作", systemImage: "plus.circle") }
            } header: { Text("本周工作 · " + date.startOfWeek.asShortDateString + " 起") }
            if range == 1 {
                ForEach(days, id: \.self) { day in
                    Section(day.asShortDateString + " " + AppFormat.weekdayName(day.mondayBasedWeekday)) {
                        let daily = plans(on: day)
                        let scheduled = slots(on: day)
                        if daily.isEmpty && scheduled.isEmpty { hint("暂无安排") }
                        ForEach(daily) { PlanNotebookRow(item: $0, date: day, onEdit: onEdit) }
                        ForEach(scheduled.filter { !$0.item.isPlan }) { entry in
                            Button { onEdit(entry.item) } label: {
                                Text("\(entry.start.asTimeString) \(entry.item.title)").font(.subheadline).foregroundStyle(.secondary)
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("plannerNotebook")
    }
    private func hint(_ text: String) -> some View { Text(text).font(.caption).foregroundStyle(.secondary) }
    private func progress(_ plans: [ScheduleItem], on date: Date) -> some View {
        let done = plans.filter { PlannerEngine.completed($0, on: date, records: completions) }.count
        return HStack {
            Text("已完成 \(done) / \(plans.count)").font(.subheadline.weight(.semibold)).accessibilityIdentifier("plannerProgress")
            if !plans.isEmpty { ProgressView(value: Double(done), total: Double(plans.count)).frame(maxWidth: 100) }
        }
    }
}

struct PlanNotebookRow: View {
    let item: ScheduleItem
    let date: Date
    let onEdit: (ScheduleItem) -> Void
    @Query private var records: [PlanCompletion]
    private var done: Bool { PlannerEngine.completed(item, on: date, records: records) }
    var body: some View {
        HStack(spacing: 12) {
            PlanCompletionButton(item: item, date: date)
            Button { onEdit(item) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title).font(.subheadline.weight(.medium)).strikethrough(done).foregroundStyle(done ? .secondary : .primary)
                    HStack {
                        if item.planHasTime { Text(item.timeText) }
                        else { Text(item.planScopeRaw == 1 ? "本周完成" : "当天完成") }
                        if item.planRepeatRaw != 0 { Text("· " + PlannerEngine.description(item)) }
                    }.font(.caption).foregroundStyle(.secondary)
                    if !item.note.isEmpty { Text(item.note).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
        }.padding(.vertical, 3)
    }
}

struct PlanCompletionButton: View {
    let item: ScheduleItem
    let date: Date
    @Environment(\.modelContext) private var context
    @Query private var records: [PlanCompletion]
    @State private var error: String?
    private var done: Bool { PlannerEngine.completed(item, on: date, records: records) }
    var body: some View {
        Button {
            let target = PlannerEngine.period(for: item, on: date)
            let matching = records.filter { $0.itemID == item.id && $0.scopeRaw == item.planScopeRaw && Calendar.current.isDate($0.periodDate, inSameDayAs: target) }
            if matching.isEmpty { context.insert(PlanCompletion(itemID: item.id, periodDate: target, scopeRaw: item.planScopeRaw)) }
            else { for record in matching { context.delete(record) } }
            do { try context.save() } catch { context.rollback(); self.error = error.localizedDescription }
        } label: {
            Image(systemName: done ? "checkmark.circle.fill" : "circle").font(.title2).foregroundStyle(done ? Color.accentColor : Color.secondary)
                .frame(width: 40, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel((done ? "撤销完成：" : "完成：") + item.title)
        .alert("记录失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("好", role: .cancel) {} } message: { Text(error ?? "") }
    }
}
