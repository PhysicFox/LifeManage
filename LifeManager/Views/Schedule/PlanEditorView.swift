import SwiftUI
import SwiftData

struct PlanEditorView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    var editing: ScheduleItem?
    var initialDate: Date = Date()
    var initialScope: PlanScope = .day
    @Query private var existingItems: [ScheduleItem]
    @State private var title = ""
    @State private var note = ""
    @State private var location = ""
    @State private var scope = PlanScope.day
    @State private var date = Date()
    @State private var hasTime = false
    @State private var start = Date()
    @State private var end = Date().addingTimeInterval(3600)
    @State private var repetition = PlanRepeat.once
    @State private var weekdays: Set<Int> = []
    @State private var hasEnd = false
    @State private var endDate = Date()
    @State private var loaded = false
    @State private var error: String?
    private var valid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!hasTime || minutes(end) > minutes(start))
            && (scope == .week || repetition != .weekly || !weekdays.isEmpty)
            && (!hasEnd || endDate.startOfDay >= date.startOfDay)
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("计划内容") {
                    TextField("要做什么？", text: $title).accessibilityIdentifier("planTitleInput")
                    Picker("安排到", selection: $scope) { ForEach(PlanScope.allCases) { Text($0.title).tag($0) } }
                        .accessibilityIdentifier("planScopePicker")
                    DatePicker(scope == .day ? "计划日期／开始日期" : "所在周／开始周", selection: $date, displayedComponents: .date)
                    if scope == .week { Text("归入 \(date.startOfWeek.asShortDateString) 开始的一周，周一到周日完成即可。") .font(.caption).foregroundStyle(.secondary) }
                    TextField("备注、步骤或完成标准", text: $note, axis: .vertical).lineLimit(2...5)
                    TextField("地点（可选）", text: $location)
                }
                if scope == .day {
                    Section {
                        Toggle("安排具体时间", isOn: $hasTime).accessibilityIdentifier("planHasTimeToggle")
                        if hasTime {
                            DatePicker("开始时间", selection: $start, displayedComponents: .hourAndMinute)
                            DatePicker("结束时间", selection: $end, displayedComponents: .hourAndMinute)
                            let conflicts = existingItems.filter { $0.id != editing?.id }.compactMap { $0.instance(on: date) }.filter {
                                let from = Calendar.current.date(atMinutesFromMidnight: minutes(start), of: date) ?? date
                                let to = Calendar.current.date(atMinutesFromMidnight: minutes(end), of: date) ?? date
                                return from < $0.end && to > $0.start
                            }
                            if !conflicts.isEmpty {
                                Text("所选日期的时段与“" + conflicts.map { $0.item.title }.prefix(3).joined(separator: "、") + "”重叠，可调整时间。").font(.caption).foregroundStyle(.orange)
                            }
                            if minutes(end) <= minutes(start) { Text("结束时间须晚于开始时间；跨日工作请拆成两天安排。").font(.caption).foregroundStyle(.red) }
                        }
                    } footer: { Text("有具体时间的计划自动出现在日程日视图、周历和首页；未定时间的工作留在当天清单中。") }
                }
                Section {
                    Picker("重复", selection: $repetition) {
                        ForEach(PlanRepeat.allCases.filter { scope == .day || $0 != .daily }) { Text($0.title).tag($0) }
                    }.accessibilityIdentifier("planRepeatPicker")
                    if repetition == .weekly && scope == .day {
                        ForEach(1...7, id: \.self) { day in
                            Toggle(AppFormat.weekdayName(day), isOn: Binding(get: { weekdays.contains(day) }, set: {
                                if $0 { weekdays.insert(day) } else { weekdays.remove(day) }
                            }))
                        }
                    }
                    if repetition != .once {
                        Toggle("设置结束日期", isOn: $hasEnd)
                        if hasEnd { DatePicker("结束日期（含当天／所在周）", selection: $endDate, in: date..., displayedComponents: .date) }
                    }
                } header: { Text("重复安排") }
                footer: { Text("每天或每周生成各自的待办，勾选只完成当天／当周。编辑重复规则对整条计划生效；历史完成记录保留。计划本同步应用内日程，不自动写入系统日历。") }
                if editing != nil {
                    Section { Button("删除此计划", role: .destructive) { delete() } }
                }
            }
            .navigationTitle(editing == nil ? "添加计划" : "编辑计划").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save() }.disabled(!valid) }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer(); Button("收起键盘") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
                }
            }
            .onAppear { load() }
            .onChange(of: scope) { _, new in if new == .week { hasTime = false; if repetition == .daily { repetition = .weekly } } }
            .onChange(of: date) { _, new in if endDate < new { endDate = new } }
            .onChange(of: hasTime) { _, on in if on { clampEndPastMidnight() } }
            .onChange(of: start) { _, newStart in if hasTime { clampEndAgainst(newStart) } }
            .alert("无法保存", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("好", role: .cancel) {} } message: { Text(error ?? "") }
        }
    }
    private func minutes(_ time: Date) -> Int { Calendar.current.component(.hour, from: time) * 60 + Calendar.current.component(.minute, from: time) }
    /// 默认结束时间跨午夜时钳回当天(应用不支持跨日计划,校验会禁用保存)
    private func clampEndPastMidnight() {
        guard minutes(end) <= minutes(start) else { return }
        if minutes(start) + 60 < 1440 {
            end = Calendar.current.date(byAdding: .minute, value: 60, to: start) ?? end
        } else {
            end = Calendar.current.date(atMinutesFromMidnight: 23 * 60 + 59, of: start) ?? end
        }
    }

    private func clampEndAgainst(_ newStart: Date) {
        let startMinutes = minutes(newStart)
        let endMinutes = minutes(end)
        if endMinutes <= startMinutes {
            if startMinutes + 60 < 1440 {
                end = Calendar.current.date(atMinutesFromMidnight: startMinutes + 60, of: newStart) ?? end
            } else {
                end = Calendar.current.date(atMinutesFromMidnight: 23 * 60 + 59, of: newStart) ?? end
            }
        }
    }

    private func load() {
        guard !loaded else { return }; loaded = true
        scope = initialScope; date = initialDate; endDate = initialDate; weekdays = [initialDate.mondayBasedWeekday]
        guard let item = editing else {
            if minutes(end) <= minutes(start) {
                end = Calendar.current.date(atMinutesFromMidnight: 23 * 60 + 59, of: start) ?? end
            }
            return
        }
        title = item.title; note = item.note; location = item.location
        scope = PlanScope(rawValue: item.planScopeRaw) ?? .day
        date = item.planAnchorDate ?? item.eventStart
        hasTime = item.planHasTime; repetition = PlanRepeat(rawValue: item.planRepeatRaw) ?? .once
        weekdays = Set(item.planWeekdays.isEmpty ? [date.mondayBasedWeekday] : item.planWeekdays)
        hasEnd = item.planEndDate != nil; endDate = item.planEndDate ?? date
        start = Calendar.current.date(atMinutesFromMidnight: item.startMinute, of: date) ?? date
        end = Calendar.current.date(atMinutesFromMidnight: item.endMinute, of: date) ?? date.addingTimeInterval(3600)
    }
    private func save() {
        guard valid else { return }
        let item = editing ?? ScheduleItem()
        item.title = title.trimmingCharacters(in: .whitespacesAndNewlines); item.note = note; item.location = location
        item.isPlan = true; item.planScopeRaw = scope.rawValue; item.planHasTime = scope == .day && hasTime
        item.planRepeatRaw = repetition.rawValue; item.planAnchorDate = date.startOfDay
        item.planEndDate = repetition != .once && hasEnd ? endDate.startOfDay : nil
        item.planWeekdays = weekdays.sorted(); item.isRecurring = false
        item.startMinute = minutes(start); item.endMinute = minutes(end)
        item.eventStart = Calendar.current.date(atMinutesFromMidnight: minutes(start), of: date) ?? date
        item.eventEnd = Calendar.current.date(atMinutesFromMidnight: minutes(end), of: date) ?? date
        if editing == nil { item.kind = .activity; item.colorHex = "#5B8DEF"; context.insert(item) }
        do { try context.save(); dismiss() } catch { context.rollback(); self.error = error.localizedDescription }
    }
    private func delete() {
        guard let item = editing else { return }
        let itemID = item.id
        do {
            let logs = try context.fetch(FetchDescriptor<PlanCompletion>(predicate: #Predicate { $0.itemID == itemID }))
            for log in logs { context.delete(log) }; context.delete(item)
            try context.save(); dismiss()
        } catch { context.rollback(); self.error = error.localizedDescription }
    }
}
