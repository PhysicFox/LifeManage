import SwiftUI
import SwiftData

// MARK: - 药物列表

struct MedicationListView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Medication.createdAt) private var medications: [Medication]

    /// 单一 sheet 路由(避免同视图多 .sheet 修饰符的歧义)
    enum EditorRoute: Identifiable {
        case New
        case edit(Medication)

        var id: String {
            switch self {
            case .New: return "new"
            case .edit(let med): return med.id.uuidString
            }
        }

        var editing: Medication? {
            switch self {
            case .New: return nil
            case .edit(let med): return med
            }
        }
    }

    @State private var editorRoute: EditorRoute?
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var notifications = NotificationService.shared
    @State private var notificationStatus = "正在检查系统提醒…"
    @State private var notificationsAllowed = false
    @State private var syncing = false

    var body: some View {
        List {
            Section("定时系统提醒") {
                Text(notificationStatus).font(.footnote).foregroundStyle(.secondary)
                Button("开启并同步系统提醒") {
                    Task {
                        syncing = true
                        _ = await notifications.requestAuthorization()
                        notifications.syncMedicationReminders(meds: medications)
                        await notifications.waitForSync()
                        await refreshStatus(); syncing = false
                    }
                }.disabled(syncing)
                if !notificationsAllowed {
                    Button("打开系统通知设置") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
                if let error = notifications.lastSyncError { Text(error).font(.caption).foregroundStyle(.red) }
                Text("到点由系统发送通知，锁屏长按或展开后可点「确认已服用」；点通知本身只打开确认框，不自动记为已服。通知横幅及声音仍受专注模式和系统设置影响。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if medications.isEmpty {
                Text("还没有药物。点击右上角 + 添加,可自定义服药周期与提醒时间。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(medications) { med in
                Button {
                    editorRoute = .edit(med)
                } label: {
                    medRow(med)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(role: .destructive) {
                        context.delete(med)
                        try? context.save()
                        syncReminders()
                    } label: {
                        Label("删除药物", systemImage: "trash")
                    }
                }
            }
        }
        .navigationTitle("用药管理")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink {
                    MedicationHistoryView()
                } label: {
                    Image(systemName: "clock.arrow.circlepath")
                }
                .accessibilityLabel("服药历史")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editorRoute = .New
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("添加药物")
            }
        }
        .task { await refreshStatus() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await refreshStatus() } } }
        .onChange(of: editorRoute == nil) { _, closed in if closed { Task { await notifications.waitForSync(); await refreshStatus() } } }
        .sheet(item: $editorRoute) { route in
            MedicationEditorView(editing: route.editing)
        }
    }

    private func refreshStatus() async {
        (notificationStatus, notificationsAllowed) = await notifications.status()
    }

    private func medRow(_ med: Medication) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(med.name)
                    .font(.subheadline.weight(.semibold))
                if !med.dosage.isEmpty {
                    Text(med.dosage)
                        .font(.caption)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }
                Spacer()
                if !med.isActive {
                    Text("已停用")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Text(med.cycleText).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ForEach(med.sortedTimes, id: \.self) { minutes in
                    Text(minutes.asClockText)
                        .font(.caption.monospacedDigit())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                }
            }
            if !med.note.isEmpty {
                Text(med.note)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func syncReminders() {
        NotificationService.shared.syncMedicationReminders(meds: medications)
    }
}

// MARK: - 药物编辑

struct MedicationEditorView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Medication.createdAt) private var allMedications: [Medication]

    var editing: Medication?

    @State private var name = ""
    @State private var dosage = ""
    @State private var timesMinutes: [Int] = []
    @State private var isActive = true
    @State private var note = ""
    @State private var newTime = Date()
    @State private var loaded = false
    @State private var cycle = MedicationCycle.daily
    @State private var intervalDays = 2
    @State private var weekdays: Set<Int> = [1, 2, 3, 4, 5]
    @State private var startDate = Calendar.current.startOfDay(for: Date())
    @State private var hasEndDate = false
    @State private var endDate = Date()
    @State private var saveError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("药物") {
                    TextField("药名(如 阿莫西林)", text: $name)
                    TextField("每次剂量(如 1 片 / 5ml)", text: $dosage)
                    Toggle("正在服用", isOn: $isActive)
                    TextField("备注(如 饭后服)", text: $note)
                }
                Section("服药周期") {
                    Picker("重复方式", selection: $cycle) {
                        ForEach(MedicationCycle.allCases) { Text($0.name).tag($0) }
                    }
                    .accessibilityIdentifier("medicationCyclePicker")
                    if cycle == .interval {
                        Stepper("每隔 \(intervalDays) 天服药", value: $intervalDays, in: 1...365)
                        Text("例如：每隔 2 天表示服药一天、间隔一天；以开始日期为第一天。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if cycle == .weekdays {
                        ForEach(1...7, id: \.self) { day in
                            Toggle(AppFormat.weekdayName(day), isOn: Binding(
                                get: { weekdays.contains(day) },
                                set: { selected in
                                    if selected { weekdays.insert(day) } else { weekdays.remove(day) }
                                }))
                        }
                    }
                    DatePicker("开始日期", selection: $startDate, displayedComponents: .date)
                    Toggle("设置疗程结束日期", isOn: $hasEndDate)
                    if hasEndDate {
                        DatePicker("结束日期（含当天）", selection: $endDate, in: startDate..., displayedComponents: .date)
                    }
                }
                Section {
                    ForEach(timesMinutes, id: \.self) { minutes in
                        HStack {
                            Text(minutes.asClockText)
                                .font(.subheadline.monospacedDigit())
                            Spacer()
                            Button(role: .destructive) {
                                timesMinutes.removeAll { $0 == minutes }
                            } label: {
                                Image(systemName: "minus.circle")
                                    .foregroundStyle(.red)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    HStack {
                        DatePicker("添加服药时间", selection: $newTime, displayedComponents: .hourAndMinute)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            let comps = Calendar.current.dateComponents([.hour, .minute], from: newTime)
                            if let h = comps.hour, let m = comps.minute {
                                let minutes = h * 60 + m
                                if !timesMinutes.contains(minutes) {
                                    timesMinutes.append(minutes)
                                }
                            }
                        } label: {
                            Label("确认添加", systemImage: "plus.circle.fill").font(.caption)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("确认添加该时间")
                    }
                } header: {
                    Text("服药日的提醒时间")
                } footer: {
                    Text("点击「确认添加」加入时间，再点右上角保存；保存后申请系统通知权限并安排定时提醒。仅在周期内的服药日提醒，可在通知上确认已服或跳过。自定间隔、未来开始或有截止日期的计划按最近最多 60 条提醒排队；打开 App 时自动补充，长期不用时请定期打开。")
                }
                if editing != nil {
                    Section {
                        Button("删除此药物", role: .destructive) { deleteMed() }
                    }
                }
            }
            .navigationTitle(editing == nil ? "添加药物" : "编辑药物")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || timesMinutes.isEmpty || (cycle == .weekdays && weekdays.isEmpty) || (hasEndDate && endDate < startDate))
                }
            }
            .onAppear(perform: loadEditing)
            .onChange(of: startDate) { _, new in if endDate < new { endDate = new } }
            .alert("保存失败", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(saveError ?? "") }
        }
    }

    private func loadEditing() {
        guard !loaded else { return }
        loaded = true
        guard let med = editing else { return }
        name = med.name
        dosage = med.dosage
        timesMinutes = med.timesMinutes
        isActive = med.isActive
        note = med.note
        cycle = med.cycle
        intervalDays = med.intervalDays
        weekdays = Set(med.weekdays)
        startDate = med.startDate ?? Calendar.current.startOfDay(for: med.createdAt)
        hasEndDate = med.endDate != nil
        endDate = med.endDate ?? max(startDate, Date())
    }

    private func save() {
        let med = editing ?? Medication()
        med.name = name.trimmingCharacters(in: .whitespaces)
        med.dosage = dosage.trimmingCharacters(in: .whitespaces)
        med.timesMinutes = timesMinutes
        med.isActive = isActive
        med.note = note
        med.cycle = cycle
        med.intervalDays = intervalDays
        med.weekdays = weekdays.sorted()
        med.startDate = Calendar.current.startOfDay(for: startDate)
        med.endDate = hasEndDate ? Calendar.current.startOfDay(for: endDate) : nil
        if editing == nil {
            context.insert(med)
        }
        do { try context.save() }
        catch { saveError = error.localizedDescription; return }

        // 请求通知权限并同步提醒
        Task {
            let granted = await NotificationService.shared.requestAuthorization()
            let updated = (try? context.fetch(FetchDescriptor<Medication>())) ?? []
            await MainActor.run {
                NotificationService.shared.syncMedicationReminders(meds: updated)
            }
            _ = granted
        }
        dismiss()
    }

    private func deleteMed() {
        guard let med = editing else { return }
        context.delete(med)
        try? context.save()
        // 移除其提醒
        let remaining = (try? context.fetch(FetchDescriptor<Medication>())) ?? []
        NotificationService.shared.syncMedicationReminders(meds: remaining)
        dismiss()
    }
}

// MARK: - 服药历史

struct MedicationHistoryView: View {
    @Query(sort: \MedicationLog.scheduledAt, order: .reverse) private var logs: [MedicationLog]

    private var last7DaysLogs: [MedicationLog] {
        let cutoff = Date().addingDays(-7)
        return logs.filter { $0.scheduledAt >= cutoff }
    }

    private var adherence: Double {
        guard !last7DaysLogs.isEmpty else { return -1 }
        let taken = last7DaysLogs.filter(\.taken).count
        return Double(taken) / Double(last7DaysLogs.count)
    }

    var body: some View {
        List {
            if adherence >= 0 {
                Section("近 7 天") {
                    HStack {
                        Text("按时服用率")
                        Spacer()
                        Text("\(String(format: "%.0f", adherence * 100))%")
                            .font(.headline)
                            .foregroundStyle(adherence > 0.8 ? Theme.deficitGood : Theme.surplusBad)
                    }
                }
            }
            if logs.isEmpty {
                Text("暂无服药记录")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(groupedByDay, id: \.day) { group in
                Section(group.day.asShortDateString) {
                    ForEach(group.logs) { log in
                        HStack {
                            Text(log.scheduledAt.asTimeString)
                                .font(.subheadline.monospacedDigit())
                            Text(log.medicationName)
                                .font(.subheadline)
                            Spacer()
                            Label(log.taken ? "已服" : "已跳过",
                                  systemImage: log.taken ? "checkmark.circle.fill" : "minus.circle")
                                .font(.caption)
                                .foregroundStyle(log.taken ? Theme.deficitGood : .secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("服药历史")
    }

    private var groupedByDay: [(day: Date, logs: [MedicationLog])] {
        var result: [(Date, [MedicationLog])] = []
        for log in logs {
            let day = Calendar.current.startOfDay(for: log.scheduledAt)
            if result.last?.0 == day {
                result[result.count - 1].1.append(log)
            } else {
                result.append((day, [log]))
            }
        }
        return result.map { (day: $0.0, logs: $0.1) }
    }
}
