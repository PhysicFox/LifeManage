import SwiftUI
import SwiftData

// MARK: - 日程主页

struct ScheduleView: View {
    init(initialMode: Int = 0) { _mode = State(initialValue: initialMode) }
    @Environment(\.modelContext) private var context
    @Query private var items: [ScheduleItem]

    /// 单一 sheet 路由(避免同视图多 .sheet 修饰符的歧义)
    enum ScheduleRoute: Identifiable {
        case editor(ScheduleItem?)
        case aiParse
        case calendarImport
        case semesterSettings
        case plan(ScheduleItem?, PlanScope)

        var id: String {
            switch self {
            case .editor(let item): return "editor-\(item?.id.uuidString ?? "new")"
            case .aiParse: return "ai"
            case .calendarImport: return "calendar"
            case .semesterSettings: return "semester"
            case .plan(let item, let scope): return "plan-\(item?.id.uuidString ?? "new")-\(scope.rawValue)"
            }
        }
    }

    private var weekTitle: String {
        let start = selectedDate.startOfWeek
        let end = start.addingDays(6)
        if let semesterStart = ScheduleItem.semesterStart,
           let week = ScheduleItem.weekNumberOf(selectedDate, semesterStart: semesterStart) {
            return "第\(week)周 · \(start.asShortDateString)"
        }
        return "\(start.asShortDateString) - \(end.asShortDateString)"
    }

    private var weekSubTitle: String {
        selectedDate.mondayBasedWeekday == Date().mondayBasedWeekday &&
        Calendar.current.isDate(selectedDate.startOfWeek, inSameDayAs: Date().startOfWeek) ? "本周,点回今天" : "点回今天"
    }

    @State private var selectedDate = Date()
    @State private var mode = 0 // 0=日视图 1=周视图
    @State private var route: ScheduleRoute?

    private var weekDays: [Date] { selectedDate.weekIntervalDays() }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                weekStrip
                Picker("视图", selection: $mode) {
                    Text("日视图").tag(0)
                    Text("周视图").tag(1)
                    Text("计划本").tag(2)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)

                if mode == 0 {
                    DayTimelineView(date: selectedDate, instances: instances(on: selectedDate)) { item in
                        edit(item)
                    }
                } else if mode == 1 {
                    WeekGridView(base: selectedDate.startOfWeek, items: items) { day in
                        selectedDate = day
                        mode = 0
                    } onTapItem: { item in
                        edit(item)
                    }
                } else {
                    PlannerNotebookView(date: selectedDate, onEdit: edit, onAdd: { route = .plan(nil, $0) })
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("日程")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 10) {
                        Button {
                            selectedDate = selectedDate.addingDays(-7)
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .accessibilityLabel("上一周")

                        Button {
                            selectedDate = Date()
                        } label: {
                            VStack(spacing: 0) {
                                Text(weekTitle).font(.subheadline.bold())
                                Text(weekSubTitle).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityLabel("回到今天")

                        Button {
                            selectedDate = selectedDate.addingDays(7)
                        } label: {
                            Image(systemName: "chevron.right")
                        }
                        .accessibilityLabel("下一周")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { route = .plan(nil, .day); mode = 2 } label: { Label("添加计划", systemImage: "checklist") }
                        Button { route = .plan(nil, .week); mode = 2 } label: { Label("添加本周工作", systemImage: "calendar.badge.clock") }
                        Divider()
                        Button {
                            route = .editor(nil)
                        } label: {
                            Label("手动添加", systemImage: "square.and.pencil")
                        }
                        Button {
                            route = .aiParse
                        } label: {
                            Label("AI 识别(截图/文字)", systemImage: "sparkles")
                        }
                        Button {
                            route = .calendarImport
                        } label: {
                            Label("导入系统日历", systemImage: "calendar.badge.plus")
                        }
                        Divider()
                        Button {
                            route = .semesterSettings
                        } label: {
                            Label("学期第一周设置…", systemImage: "flag")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("添加日程")
                }
            }
            .sheet(item: $route) { r in
                switch r {
                case .editor(let item):
                    ScheduleEditorView(editing: item)
                case .aiParse:
                    ScheduleAIParseSheet()
                case .calendarImport:
                    CalendarImportSheet(initialDate: selectedDate)
                case .semesterSettings:
                    SemesterSettingsSheet()
                case .plan(let item, let scope):
                    PlanEditorView(editing: item, initialDate: selectedDate, initialScope: scope)
                }
            }
        }
    }

    private func edit(_ item: ScheduleItem) {
        route = item.isPlan ? .plan(item, PlanScope(rawValue: item.planScopeRaw) ?? .day) : .editor(item)
    }

    private func instances(on date: Date) -> [ScheduleInstance] {
        items.compactMap { $0.instance(on: date) }.sorted { $0.start < $1.start }
    }

    // MARK: 周选择条

    private var weekStrip: some View {
        HStack(spacing: 6) {
            ForEach(weekDays, id: \.self) { day in
                Button {
                    selectedDate = day
                } label: {
                    dayChip(day)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("scheduleDay-" + AppFormat.isoDate.string(from: day))
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    private func dayChip(_ day: Date) -> some View {
        let isSelected = Calendar.current.isDate(day, inSameDayAs: selectedDate)
        let isToday = Calendar.current.isDateInToday(day)
        let count = instances(on: day).count + items.filter { $0.isPlan && !$0.planHasTime && $0.planScopeRaw == 0 && PlannerEngine.occurs($0, on: day) }.count
        return VStack(spacing: 3) {
            Text(AppFormat.weekdayName(day.mondayBasedWeekday).replacingOccurrences(of: "周", with: ""))
                .font(.caption2)
            Text("\(Calendar.current.component(.day, from: day))")
                .font(.subheadline.bold())
            Circle()
                .fill(count > 0 ? Color.accentColor : .clear)
                .frame(width: 4, height: 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(
            isSelected ? Color.accentColor.opacity(0.16) : Color.clear,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isToday ? Color.accentColor : Color.clear, lineWidth: 1.5)
        )
        .foregroundStyle(isSelected ? Color.accentColor : .primary)
    }
}

// MARK: - 日视图时间轴

struct DayTimelineView: View {
    let date: Date
    let instances: [ScheduleInstance]
    let onTap: (ScheduleItem) -> Void

    @Environment(\.modelContext) private var context
    @State private var selectionMode = false
    @State private var selected: Set<UUID> = []

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                // 批量操作条
                HStack {
                    Button(selectionMode ? "完成" : "选择") {
                        selectionMode.toggle()
                        selected.removeAll()
                    }
                    .font(.subheadline)
                    Spacer()
                    if selectionMode {
                        Button(role: .destructive) {
                            deleteSelected()
                        } label: {
                            Label("删除所选(\(selected.count))", systemImage: "trash")
                        }
                        .disabled(selected.isEmpty)
                    }
                }
                .padding(.bottom, 4)

                if instances.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "calendar.badge.plus")
                            .font(.largeTitle)
                            .foregroundStyle(.tertiary)
                        Text("这一天暂无日程")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 90)
                }
                ForEach(instances) { instance in
                    HStack(spacing: 2) {
                        if instance.item.isPlan && !selectionMode { PlanCompletionButton(item: instance.item, date: date) }
                        Button {
                        if selectionMode {
                            toggleSelection(instance.item.id)
                        } else {
                            onTap(instance.item)
                        }
                    } label: {
                        instanceRow(instance)
                            .overlay(alignment: .leading) {
                                if selectionMode {
                                    Image(systemName: selected.contains(instance.item.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected.contains(instance.item.id) ? Color.accentColor : .secondary)
                                        .padding(.leading, -14)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            onTap(instance.item)
                        } label: {
                            Label("编辑", systemImage: "pencil")
                        }
                        if instance.item.isRecurring {
                            Button {
                                skipOnce(instance.item)
                            } label: {
                                Label("本次不上课(跳过)", systemImage: "calendar.badge.minus")
                            }
                            Button {
                                duplicateAsOneOff(instance)
                            } label: {
                                Label("复制为单次调课", systemImage: "square.on.square")
                            }
                        }
                        Button(role: .destructive) {
                            context.delete(instance.item)
                            try? context.save()
                        } label: {
                            Label(instance.item.isPlan ? "删除计划" : "删除整门", systemImage: "trash")
                        }
                    }
                    }
                }
            }
            .padding(16)
        }
    }

    private func toggleSelection(_ id: UUID) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    private func deleteSelected() {
        for instance in instances where selected.contains(instance.item.id) {
            context.delete(instance.item)
        }
        selected.removeAll()
        selectionMode = false
        try? context.save()
    }

    /// 本次跳过:把当天加入该课程的跳过日期
    private func skipOnce(_ item: ScheduleItem) {
        item.skipDates.append(date.startOfDay)
        try? context.save()
    }

    /// 复制为单次调课:生成同时间的单次日程副本
    private func duplicateAsOneOff(_ instance: ScheduleInstance) {
        let copy = ScheduleItem.makeOneOff(
            title: instance.item.title,
            start: instance.start,
            durationMinutes: instance.durationMinutes,
            location: instance.item.location,
            kind: instance.item.kind,
            colorHex: instance.item.colorHex
        )
        context.insert(copy)
        skipOnce(instance.item) // 原课程当天跳过
        try? context.save()
    }

    private func instanceRow(_ instance: ScheduleInstance) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .trailing, spacing: 2) {
                Text(instance.start.asTimeString)
                    .font(.caption.monospacedDigit())
                Text(instance.end.asTimeString)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(width: 46)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(instance.item.title)
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(instance.item.isPlan ? "计划" : instance.item.kind.displayName)
                        .font(.caption2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(instance.item.color.opacity(0.15), in: Capsule())
                        .foregroundStyle(instance.item.color)
                }
                if !instance.item.location.isEmpty {
                    Label(instance.item.location, systemImage: "mappin.and.ellipse")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !instance.item.note.isEmpty {
                    Text(instance.item.note)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                HStack(spacing: 8) {
                    Text(sourceText(instance.item.source))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("\(instance.durationMinutes) 分钟")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                instance.item.color.opacity(0.10),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
        }
    }

    private func sourceText(_ source: ScheduleSource) -> String {
        switch source {
        case .manual: return "手动添加"
        case .aiParsed: return "AI 识别"
        case .calendarImport: return "来自系统日历"
        }
    }
}

// MARK: - 周视图网格(可视化核心)

/// 一周七列的时间网格,课程/活动以色块呈现,当前时刻有红线标记。
struct WeekGridView: View {
    @Query private var completions: [PlanCompletion]
    let base: Date // 周一
    let items: [ScheduleItem]
    let onTapDay: (Date) -> Void
    let onTapItem: (ScheduleItem) -> Void

    private let startHour = 6
    private let endHour = 24
    private let hourHeight: CGFloat = 46

    private var days: [Date] { (0..<7).map { base.addingDays($0) } }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    dayHeader
                    HStack(alignment: .top, spacing: 0) {
                        timeColumn
                        ForEach(days, id: \.self) { day in
                            dayColumn(day)
                        }
                    }
                    Color.clear.frame(height: 20)
                }
            }
            .onAppear {
                proxy.scrollTo("nowLine", anchor: .top)
            }
        }
    }

    private var dayHeader: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: 40)
            ForEach(days, id: \.self) { day in
                VStack(spacing: 2) {
                    Text(AppFormat.weekdayName(day.mondayBasedWeekday).replacingOccurrences(of: "周", with: ""))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("\(Calendar.current.component(.day, from: day))")
                        .font(.caption.bold())
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(
                    Calendar.current.isDateInToday(day) ? Color.accentColor.opacity(0.12) : Color.clear
                )
            }
        }
    }

    private var timeColumn: some View {
        VStack(spacing: 0) {
            ForEach(startHour..<endHour, id: \.self) { hour in
                Text("\(hour):00")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .frame(width: 40, height: hourHeight, alignment: .topTrailing)
                    .padding(.trailing, 2)
            }
        }
    }

    private func dayColumn(_ day: Date) -> some View {
        let instances = items.compactMap { $0.instance(on: day) }
        return ZStack(alignment: .topLeading) {
            // 小时网格线
            VStack(spacing: 0) {
                ForEach(startHour..<endHour, id: \.self) { _ in
                    Rectangle()
                        .fill(Color.primary.opacity(0.06))
                        .frame(height: 0.5)
                    Color.clear.frame(height: hourHeight - 0.5)
                }
            }
            // 当前时刻红线
            if Calendar.current.isDateInToday(day) {
                nowLine
            }
            // 日程块
            ForEach(instances) { instance in
                eventBlock(instance)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .onTapGesture {
            onTapDay(day)
        }
    }

    private var nowLine: some View {
        let now = Date()
        let minutes = Calendar.current.component(.hour, from: now) * 60
            + Calendar.current.component(.minute, from: now)
        let y = CGFloat(max(0, minutes - startHour * 60)) / 60 * hourHeight
        return Rectangle()
            .fill(Theme.move)
            .frame(height: 1.5)
            .offset(y: y)
            .id("nowLine")
    }

    private func eventBlock(_ instance: ScheduleInstance) -> some View {
        let cal = Calendar.current
        let startMinutes = cal.component(.hour, from: instance.start) * 60
            + cal.component(.minute, from: instance.start)
        let y = CGFloat(max(0, startMinutes - startHour * 60)) / 60 * hourHeight
        let height = max(CGFloat(instance.durationMinutes) / 60 * hourHeight, 22)

        return Button {
            onTapItem(instance.item)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(instance.item.title)
                    .strikethrough(instance.item.isPlan && PlannerEngine.completed(instance.item, on: instance.start, records: completions))
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(2)
                Text(instance.start.asTimeString)
                    .font(.system(size: 8))
                    .opacity(0.85)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(instance.item.color.opacity(0.88), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
        .frame(height: height)
        .offset(y: y)
        .padding(.horizontal, 1.5)
    }
}


// MARK: - 学期第一周设置

struct SemesterSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var startDate: Date

    init() {
        _startDate = State(initialValue: ScheduleItem.semesterStart ?? Date().startOfWeek)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("学期第一周的周一", selection: $startDate, displayedComponents: .date)
                } footer: {
                    let week = ScheduleItem.weekNumberOf(Date(), semesterStart: startDate)
                    Text("课程「限定周次」以此为准。当前日期处于第 \(week.map { String($0) } ?? "—") 周。保存后立即按周次过滤日程。")
                }
                Section {
                    Button("保存") {
                        ScheduleItem.setSemesterStart(startDate)
                        dismiss()
                    }
                }
            }
            .navigationTitle("学期设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("关闭") { dismiss() } }
            }
        }
    }
}
