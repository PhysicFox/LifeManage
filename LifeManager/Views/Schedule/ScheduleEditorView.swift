import SwiftUI
import SwiftData

// MARK: - 日程编辑器

struct ScheduleEditorView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    var editing: ScheduleItem?

    @State private var title = ""
    @State private var kind: ScheduleKind = .activity
    @State private var isRecurring = false
    @State private var weekday = 1
    @State private var startTimeMinutes = 8 * 60
    @State private var endTimeMinutes = 9 * 60 + 40
    @State private var startDate = Date()
    @State private var endDate = Date().addingTimeInterval(5400)
    @State private var location = ""
    @State private var note = ""
    @State private var colorHex = Theme.scheduleColors[0]
    @State private var weekRangeEnabled = false
    @State private var weekStart = 1
    @State private var weekEnd = 18
    @State private var skipDates: [Date] = []
    @State private var newSkipDate = Date().startOfWeek
    @State private var semesterStartDraft: Date = ScheduleItem.semesterStart ?? Date().startOfWeek
    @State private var loaded = false

    var body: some View {
        if let editing, editing.isPlan { PlanEditorView(editing: editing) }
        else { originalEditor }
    }
    private var originalEditor: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    TextField("名称(如:高等数学)", text: $title)
                    Picker("类型", selection: $kind) {
                        ForEach(ScheduleKind.allCases, id: \.self) { k in
                            Text(k.displayName).tag(k)
                        }
                    }
                    TextField("地点(可选)", text: $location)
                }

                Section("时间") {
                    Toggle("每周重复(课程)", isOn: $isRecurring)
                    if isRecurring {
                        Picker("星期", selection: $weekday) {
                            ForEach(1...7, id: \.self) { d in
                                Text(AppFormat.weekdayName(d)).tag(d)
                            }
                        }
                        Picker("开始时间", selection: $startTimeMinutes) { timeOptions }
                        Picker("结束时间", selection: $endTimeMinutes) { timeOptions }
                        Toggle("限定上课周次", isOn: $weekRangeEnabled)
                        if weekRangeEnabled {
                            DatePicker("学期第一周(周一)", selection: $semesterStartDraft, displayedComponents: .date)
                            let start = ScheduleItem.semesterStart ?? semesterStartDraft
                            let currentWeek = ScheduleItem.weekNumberOf(Date(), semesterStart: start)
                            HStack {
                                Text("当前日期")
                                Spacer()
                                Text(currentWeek.map { "第\($0)周" } ?? "早于第 1 周").foregroundStyle(.secondary)
                            }
                            Picker("起始周", selection: $weekStart) {
                                ForEach(1...25, id: \.self) { w in Text("第\(w)周").tag(w) }
                            }
                            Picker("结束周", selection: $weekEnd) {
                                ForEach(weekStart...25, id: \.self) { w in Text("第\(w)周").tag(w) }
                            }
                        }
                    } else {
                        DatePicker("开始", selection: $startDate)
                        DatePicker("结束", selection: $endDate,
                                   in: startDate.addingTimeInterval(300)...Date.distantFuture)
                    }
                }

                if isRecurring {
                    Section("跳过的日期(本次不上)") {
                        ForEach(skipDates.sorted(), id: \.self) { d in
                            HStack {
                                Text(d.asShortDateString)
                                Spacer()
                                Button {
                                    skipDates.removeAll { Calendar.current.isDate($0, inSameDayAs: d) }
                                } label: {
                                    Image(systemName: "minus.circle").foregroundStyle(.red)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        DatePicker("添加跳过日期", selection: $newSkipDate, displayedComponents: .date)
                        Button {
                            let d = newSkipDate.startOfDay
                            if !skipDates.contains(where: { Calendar.current.isDate($0, inSameDayAs: d) }) {
                                skipDates.append(d)
                            }
                        } label: {
                            Label("加入跳过列表", systemImage: "plus")
                        }
                    }
                }

                Section("其他") {
                    TextField("备注(可选)", text: $note, axis: .vertical)
                        .lineLimit(2...4)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("颜色").font(.subheadline)
                        HStack(spacing: 12) {
                            ForEach(Theme.scheduleColors, id: \.self) { hex in
                                Button {
                                    colorHex = hex
                                } label: {
                                    Circle()
                                        .fill(Color(hex: hex))
                                        .frame(width: 26, height: 26)
                                        .overlay(
                                            Circle().stroke(Color.primary.opacity(colorHex == hex ? 0.8 : 0), lineWidth: 2)
                                                .frame(width: 32, height: 32)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if editing != nil {
                    Section {
                        Button("删除此日程", role: .destructive) { deleteItem() }
                    }
                }
            }
            .navigationTitle(editing == nil ? "添加日程" : "编辑日程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                        .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear(perform: loadEditing)
        }
    }

    private var timeOptions: some View {
        ForEach(Array(stride(from: 6 * 60, through: 23 * 60 + 45, by: 15)), id: \.self) { m in
            Text(m.asClockText).tag(m)
        }
    }

    private func loadEditing() {
        guard !loaded else { return }
        loaded = true
        guard let item = editing else { return }
        title = item.title
        kind = item.kind
        location = item.location
        note = item.note
        colorHex = item.colorHex
        weekRangeEnabled = item.weekRangeEnabled
        weekStart = item.weekStart
        weekEnd = item.weekEnd
        skipDates = item.skipDates
        isRecurring = item.isRecurring
        if item.isRecurring {
            weekday = item.weekday
            startTimeMinutes = item.startMinute
            endTimeMinutes = item.endMinute
        } else {
            startDate = item.eventStart
            endDate = item.eventEnd
        }
    }

    private func save() {
        let item = editing ?? ScheduleItem()
        item.title = title.trimmingCharacters(in: .whitespaces)
        item.kind = kind
        item.location = location
        item.note = note
        item.colorHex = colorHex
        item.isRecurring = isRecurring
        if isRecurring {
            item.weekday = weekday
            item.startMinute = startTimeMinutes
            item.endMinute = max(endTimeMinutes, startTimeMinutes + 15)
            item.weekRangeEnabled = weekRangeEnabled
            item.weekStart = weekStart
            item.weekEnd = max(weekEnd, weekStart)
            item.skipDates = skipDates.map { $0.startOfDay }
            if weekRangeEnabled {
                ScheduleItem.setSemesterStart(semesterStartDraft)
            }
        } else {
            item.eventStart = startDate
            item.eventEnd = max(endDate, startDate.addingTimeInterval(300))
        }
        if editing == nil {
            item.source = .manual
            context.insert(item)
        }
        try? context.save()
        dismiss()
    }

    private func deleteItem() {
        if let item = editing {
            context.delete(item)
            try? context.save()
        }
        dismiss()
    }
}
