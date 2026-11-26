import SwiftUI
import SwiftData
import PhotosUI

// MARK: - AI 总控助手
// 语音/文字/图片输入 → 理解意图 → 执行(创建日程/记录用药)或基于当日上下文问答。

struct AssistantChatMessage: Identifiable {
    var id = UUID()
    let role: Role
    var text: String
    var image: UIImage?
    var mode: Int = 0
    enum Role: String { case user, assistant, system }
}

struct AssistantAppliedOperation: Identifiable {
    let id = UUID()
    let label: String
    let ok: Bool
}

struct AssistantView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \ScheduleItem.createdAt) private var scheduleItems: [ScheduleItem]
    @Query(sort: \Medication.createdAt) private var medications: [Medication]
    @Query(sort: \MealRecord.date, order: .reverse) private var meals: [MealRecord]
    @Query private var planCompletions: [PlanCompletion]

    @Query(sort: \ChatMessageRecord.createdAt) private var storedMessages: [ChatMessageRecord]
    @State private var pendingActions: [PreparedAssistantAction] = []
    @State private var pendingUserText = ""
    @State private var pendingHasImage = false
    @State private var mode = 0
    @State private var loadedHistory = false
    @State private var requestTask: Task<Void, Never>?
    @State private var photoTask: Task<Void, Never>?
    @State private var loadingPhoto = false
    @State private var clearHistory = false
    @State private var messages: [AssistantChatMessage] = []
    @State private var inputText = ""
    @State private var attachedImage: UIImage?
    @State private var photoItem: PhotosPickerItem?
    @State private var waiting = false
    @StateObject private var speech = SpeechService()
    @FocusState private var inputFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("对话模式", selection: $mode) { Text("对话").tag(0); Text("执行指令").tag(1) }
                    .pickerStyle(.segmented).padding(.horizontal).padding(.top, 8).disabled(waiting)
                Text(mode == 0 ? "DeepSeek · 可以直接聊天、追问或发图片" : "DeepSeek · 可新增／修改日程、确认用药；核对方案后执行")
                    .font(.caption).foregroundStyle(.secondary).padding(.vertical, 8)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            if messages.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Label("试试这样说", systemImage: "sparkles")
                                        .font(.subheadline.bold())
                                    Text(mode == 0 ? "“帮我安排本周的学习节奏”\n“解释一下这个概念，再举个例子”\n“帮我把这段话改清楚”" : "“下周三下午3点到5点安排社团例会”\n“今天维生素D吃过了”\n“明天有什么安排？”")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                    Text("文字、语音和图片均可。记录保存在本机；每次发送会携带最近相关文字对话。普通对话不读取应用内日程和用药信息。")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.top, 30)
                            }
                            ForEach(messages) { message in
                                bubble(message)
                                    .id(message.id)
                            }
                            ForEach(pendingActions) { action in
                                VStack(alignment: .leading, spacing: 12) {
                                    Label("待核对，尚未执行", systemImage: "checklist").font(.subheadline.bold())
                                    Text(action.summary).font(.subheadline).textSelection(.enabled)
                                    HStack {
                                        Button(Self.confirmLabel(action.operation.type)) { confirm(action) }
                                            .buttonStyle(.borderedProminent).disabled(waiting)
                                        Button("取消此操作", role: .cancel) {
                                            pendingActions.removeAll { $0.id == action.id }
                                            appendMessage(AssistantChatMessage(role: .system, text: "已取消待确认操作，未修改记录。", image: nil))
                                        }.buttonStyle(.bordered)
                                    }
                                }.padding(12).background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                            }
                            if waiting {
                                HStack(spacing: 8) {
                                    ProgressView()
                                    Text("助手思考中…").font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(14)
                    }
                    .onChange(of: messages.count) { _, _ in
                        if let last = messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
                Divider()
                inputBar
            }
            .navigationTitle("AI 对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("清空记录", role: .destructive) { clearHistory = true }.disabled(waiting || messages.isEmpty) }
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } }
            }
            .task { loadHistory() }
            .onChange(of: photoItem) { _, item in
                guard let item else { return }; photoTask?.cancel(); loadingPhoto = true
                photoTask = Task {
                    defer { if !Task.isCancelled { loadingPhoto = false } }
                    let data = try? await item.loadTransferable(type: Data.self)
                    let image = await Task.detached(priority: .userInitiated) { data.flatMap { UIImage(data: $0) }.map { ImageStore.downscale($0) } }.value
                    if !Task.isCancelled { attachedImage = image }
                }
            }
            .onDisappear { requestTask?.cancel(); photoTask?.cancel(); waiting = false; pendingActions = []; speech.stop() }
            .alert("清空本机对话记录？", isPresented: $clearHistory) {
                Button("取消", role: .cancel) {}
                Button("清空", role: .destructive) {
                    for record in storedMessages { context.delete(record) }
                    do { try context.save(); messages = [] }
                    catch { context.rollback(); messages.append(AssistantChatMessage(role: .system, text: "清空失败，请重试。", image: nil)) }
                }
            } message: { Text("将删除本机保存的聊天与附件，已经创建的日程和用药记录保留。") }

        }
    }

    // MARK: 气泡

    @ViewBuilder
    private func bubble(_ message: AssistantChatMessage) -> some View {
        HStack {
            if message.role == .user { Spacer(minLength: 40) }
            VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 6) {
                if let img = message.image {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 150)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                if !message.text.isEmpty {
                    Text(message.text).textSelection(.enabled)
                        .font(.subheadline)
                        .padding(12)
                        .background(
                            message.role == .user ? Color.accentColor.opacity(0.16) : Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                }
            }
            if message.role != .user { Spacer(minLength: 40) }
        }
    }

    // MARK: 输入栏

    private var inputBar: some View {
        VStack(spacing: 8) {
            if let img = attachedImage {
                HStack {
                    Image(uiImage: img).resizable().scaledToFit().frame(height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    Spacer()
                    Button { attachedImage = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
            }
            if speech.isRecording {
                HStack(spacing: 8) {
                    Circle().fill(.red).frame(width: 9, height: 9)
                    Text(speech.transcript.isEmpty ? "正在聆听,说完请点停止…" : speech.transcript)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                    Button(speech.isRecording ? "停止" : "") {
                        inputText = speech.transcript
                        speech.stop()
                    }
                    .disabled(!speech.isRecording)
                }
                .padding(.horizontal, 12)
                .font(.footnote)
            }
            if let err = speech.errorMessage {
                Text(err).font(.caption2).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
            }
            HStack(spacing: 10) {
                PhotosPicker(selection: $photoItem, matching: .images) {
                    Image(systemName: "photo")
                }.disabled(waiting || loadingPhoto).accessibilityLabel("添加对话图片")
                Button {
                    if speech.isRecording { inputText = speech.transcript; speech.stop() }
                    else { speech.toggleRecording { inputText = $0 } }
                } label: {
                    Image(systemName: speech.isRecording ? "stop.circle.fill" : "mic.circle.fill")
                        .font(.title2)
                        .foregroundStyle(speech.isRecording ? .red : .accentColor)
                }
                .disabled(waiting)
                .accessibilityLabel("语音输入")
                TextField("输入消息…", text: $inputText, axis: .vertical)
                    .accessibilityIdentifier("assistantMessageInput")
                    .focused($inputFocused)
                    .lineLimit(1...4)
                    .onSubmit { send() }
                Button {
                    send()
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                }
                .accessibilityLabel("发送消息")
                .disabled(loadingPhoto || waiting || (inputText.trimmingCharacters(in: .whitespaces).isEmpty && attachedImage == nil))
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
    }

    // MARK: 发送与执行

    private func loadHistory() {
        guard !loadedHistory else { return }; loadedHistory = true
        messages = storedMessages.suffix(200).map { record in
            AssistantChatMessage(id: record.id, role: .init(rawValue: record.roleRaw) ?? .system,
                                 text: record.text, image: record.imageData.flatMap { UIImage(data: $0) }, mode: record.modeRaw)
        }
    }
    private func appendMessage(_ message: AssistantChatMessage, imageData: Data? = nil) {
        var value = message; value.mode = mode
        messages.append(value)
        let record = ChatMessageRecord(); record.id = value.id; record.roleRaw = value.role.rawValue
        record.text = value.text; record.modeRaw = mode; record.imageData = imageData
        context.insert(record)
        do { try context.save() }
        catch {
            context.rollback()
            messages.append(AssistantChatMessage(role: .system, text: "本条对话未能保存到本机，请稍后重试。", image: nil))
        }
    }
    private func send() {
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines), image = attachedImage
        guard (!text.isEmpty || image != nil), !waiting, !loadingPhoto else { return }
        if !pendingActions.isEmpty {
            pendingActions = []
            appendMessage(AssistantChatMessage(role: .system, text: "上一轮待确认方案已取消，未执行。", image: nil))
        }
        speech.stop(); inputFocused = false; waiting = true
        let history = messages.filter { $0.mode == mode && $0.role != .system }.suffix(12).map { AssistantHistoryTurn(role: $0.role.rawValue, text: $0.text) }
        inputText = ""; attachedImage = nil; photoItem = nil
        let instructionMode = mode == 1
        requestTask = Task {
            defer { waiting = false }
            let jpeg = image == nil ? nil : await Self.encodePhoto(image!)
            guard !Task.isCancelled else { return }
            if image != nil && jpeg == nil {
                appendMessage(AssistantChatMessage(role: .system, text: "图片处理失败，请重新选择后发送。", image: nil)); return
            }
            appendMessage(AssistantChatMessage(role: .user, text: text, image: image), imageData: jpeg)
            do {
                if instructionMode {
                    let reply = try await AssistantService.ask(context: buildContext(), userText: text, imageJPEG: jpeg, history: history)
                    try Task.checkCancellation()
                    present(reply, userText: text, hasImage: jpeg != nil)
                } else if AssistantActionPolicy.isScheduleEdit(text) {
                    appendMessage(AssistantChatMessage(role: .system, text: "普通对话不会修改应用内日程。请切换到「执行指令」，说明日程名称、原日期和新时间；本轮没有修改日程或用药记录。", image: nil))
                } else {
                    let reply = try await AssistantService.converse(text: text, imageJPEG: jpeg, history: history)
                    try Task.checkCancellation()
                    appendMessage(AssistantChatMessage(role: .assistant, text: reply, image: nil))
                }
            } catch {
                guard !Task.isCancelled else { return }
                appendMessage(AssistantChatMessage(role: .system, text: "发送失败：\(error.localizedDescription)", image: nil))
            }
        }
    }

    private nonisolated static func encodePhoto(_ img: UIImage) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            ImageStore.downscale(img, maxDimension: 1024).jpegData(compressionQuality: 0.7)
        }.value
    }

    // MARK: 上下文构建

    private func buildContext() -> AssistantContextInput {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let tomorrow = today.addingDays(1)
        let fmt = AppFormat.isoDate

        let todayItems = scheduleItems.compactMap { $0.instance(on: today) }.sorted { $0.start < $1.start }
        let tomorrowItems = scheduleItems.compactMap { $0.instance(on: tomorrow) }.sorted { $0.start < $1.start }
        var scheduleLines: [String] = []
        for item in todayItems {
            scheduleLines.append("  今天 \(item.start.asTimeString)-\(item.end.asTimeString) \(item.item.title)\(item.item.location.isEmpty ? "" : " @\(item.item.location)")")
        }
        for item in tomorrowItems {
            scheduleLines.append("  明天 \(item.start.asTimeString)-\(item.end.asTimeString) \(item.item.title)\(item.item.location.isEmpty ? "" : " @\(item.item.location)")")
        }

        for item in scheduleItems where item.isPlan && !item.planHasTime && PlannerEngine.occurs(item, on: today) {
            scheduleLines.append("  \(item.planScopeRaw == 1 ? "本周工作" : "今日待办")：\(item.title)")
        }
        var medLines: [String] = []
        for med in medications where med.isScheduled(on: Date()) {
            let times = med.sortedTimes.map { $0.asClockText }.joined(separator: "/")
            let taken = medLogsToday(for: med)
            medLines.append("  \(med.name)(\(med.dosage)) 时点:\(times)\(taken.isEmpty ? "" : ";已记录:\(taken)")")
        }

        let intake = meals
            .filter { cal.isDateInToday($0.date) }
            .reduce(0.0) { $0 + $1.totalKcal }

        // 计划本条目(今天及未来 7 天会发生的)
        var planLines: [String] = []
        for item in scheduleItems where item.isPlan {
            let occursSoon = (0...7).contains { offset in PlannerEngine.occurs(item, on: today.addingDays(offset)) }
            guard occursSoon else { continue }
            let rule = PlannerEngine.description(item)
            let done = PlannerEngine.completed(item, on: today, records: planCompletions)
            planLines.append("  \(item.title)(\(rule))\(done ? " · 今日已完成" : "")")
        }

        // 今天饮食明细
        var mealLines: [String] = []
        for meal in meals where cal.isDateInToday(meal.date) {
            let names = meal.items.map { "\($0.name) \($0.kcal.kcalText)千卡" }.joined(separator: "、")
            mealLines.append("  \(meal.mealType.displayName) \(meal.date.asTimeString):\(names.isEmpty ? "待补充摄入" : names)")
        }

        // 营养素目标与总目标
        var targetLines: [String] = []
        let ud = UserDefaults.standard
        if ud.bool(forKey: PrefKeys.customMacrosEnabled) {
            targetLines.append("  蛋白 \(ud.double(forKey: PrefKeys.proteinTarget).smartText)g · 碳水 \(ud.double(forKey: PrefKeys.carbsTarget).smartText)g · 脂肪 \(ud.double(forKey: PrefKeys.fatTarget).smartText)g")
        }
        let goalRaw = ud.integer(forKey: PrefKeys.goal)
        targetLines.append("  总目标:\(NutritionGoal(rawValue: goalRaw)?.displayName ?? "维持")")

        // 学期信息
        var semesterLine = ""
        if let start = ScheduleItem.semesterStart, let week = ScheduleItem.weekNumberOf(today, semesterStart: start) {
            semesterLine = " 当前是学期第 \(week) 周(学期第一周 \(start.asShortDateString))。"
        }

        let weekday = AppFormat.weekdayName(today.mondayBasedWeekday)

        // 可修改的用药计划(含 targetID)
        let medTargets: [String] = medications.map { med in
            let object: [String: Any] = ["id": med.id.uuidString, "name": med.name, "dosage": med.dosage,
                "times": med.sortedTimes.map { $0.asClockText }, "cycle": med.cycleText,
                "weekdays": med.weekdays, "intervalDays": med.intervalDays]
            return (try? JSONSerialization.data(withJSONObject: object)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
        // 可修改的计划本条目(含 targetID)
        let planTargets: [String] = scheduleItems.filter { $0.isPlan }.prefix(60).map { item in
            let object: [String: Any] = ["id": item.id.uuidString, "title": item.title,
                "repeat": PlannerEngine.description(item), "hasTime": item.planHasTime,
                "start": item.planHasTime ? String(format: "%02d:%02d", item.startMinute / 60, item.startMinute % 60) : "",
                "end": item.planHasTime ? String(format: "%02d:%02d", item.endMinute / 60, item.endMinute % 60) : "",
                "note": item.note]
            return (try? JSONSerialization.data(withJSONObject: object)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
        // 今天与昨天的饮食记录(含 targetID)
        let mealTargets: [String] = meals.filter { cal.isDateInToday($0.date) || cal.isDate($0.date, equalTo: today.addingDays(-1), toGranularity: .day) }.map { meal in
            let object: [String: Any] = ["id": meal.id.uuidString, "mealType": meal.mealType.rawValue,
                "date": fmt.string(from: meal.date), "time": meal.date.asTimeString,
                "items": meal.items.map { ["name": $0.name, "kcal": $0.kcal, "portion": $0.portion] }]
            return (try? JSONSerialization.data(withJSONObject: object)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }

        return AssistantContextInput(
            todayLine: "\(fmt.string(from: today)) \(weekday)",
            scheduleLines: scheduleLines,
            medicationLines: medLines,
            intakeKcal: intake,
            scheduleTargets: scheduleItems.filter { !$0.isPlan || $0.planHasTime }.prefix(100).map { item in
                let occurrences = (-7...14).compactMap { item.instance(on: today.addingDays($0)) }.prefix(8)
                    .map { "\(fmt.string(from: $0.start)) \($0.start.asTimeString)-\($0.end.asTimeString)" }
                let object: [String: Any] = ["id": item.id.uuidString, "title": item.title, "location": item.location,
                    "repeating": item.isRecurring || (item.isPlan && item.planRepeatRaw != 0),
                    "originalDate": fmt.string(from: item.planAnchorDate ?? item.eventStart), "occurrences": occurrences]
                return (try? JSONSerialization.data(withJSONObject: object)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            },
            planLines: planLines,
            mealLines: mealLines,
            targetLines: targetLines,
            semesterLine: semesterLine,
            medTargets: medTargets,
            planTargets: planTargets,
            mealTargets: mealTargets
        )
    }

    private func medLogsToday(for med: Medication) -> String {
        let cal = Calendar.current
        let logs = medLogsCache.filter { $0.medicationID == med.id && cal.isDateInToday($0.scheduledAt) }
        return logs.map { "\($0.scheduledAt.asTimeString)\($0.taken ? "已服" : "跳过")" }.joined(separator: ",")
    }

    /// 方案卡确认按钮文案：按操作类型区分，未覆盖类型给通用文案。
    static func confirmLabel(_ type: String) -> String {
        switch type {
        case "add_schedule": return "确认新增日程"
        case "update_schedule": return "确认修改日程"
        case "delete_schedule": return "确认删除日程"
        case "add_course": return "确认新增课程"
        case "add_plan": return "确认新增计划"
        case "update_plan": return "确认修改计划"
        case "complete_plan": return "确认标记完成"
        case "uncomplete_plan": return "确认取消完成"
        case "add_medication": return "确认新增用药"
        case "update_medication": return "确认修改用药"
        case "delete_medication": return "确认删除用药"
        case "take_medication": return "确认记录已服"
        case "skip_medication": return "确认记录跳过"
        case "add_meal": return "确认新增饮食"
        case "update_meal": return "确认修改饮食"
        case "delete_meal": return "确认删除饮食"
        case "set_nutrition_targets", "set_goal", "set_semester_start", "set_bmr_source": return "确认修改设置"
        default: return "确认执行"
        }
    }

    /// 用药确认记录的轻量缓存(执行/展示用)
    private var medLogsCache: [MedicationLog] {
        let cal = Calendar.current
        return allLogs.filter { cal.isDateInToday($0.scheduledAt) }
    }
}

// MARK: - 本地校验、预览与真实执行回执

extension AssistantView {
    private func present(_ reply: AssistantReply, userText: String, hasImage: Bool) {
        pendingUserText = userText; pendingHasImage = hasImage
        var accepted: [PreparedAssistantAction] = []
        var reasons: [String] = []
        for operation in reply.operations {
            do {
                let action = try AssistantActionPolicy.prepare(operation, userText: userText, schedules: scheduleItems,
                    medications: medications, logs: allLogs, meals: meals, planCompletions: planCompletions, hasImage: hasImage)
                // 全部操作一律先出方案卡,确认后才执行(2026-11-04 用户决策)
                if !accepted.contains(where: { $0.signature == action.signature && $0.summary == action.summary }) {
                    accepted.append(action)
                }
            } catch { reasons.append(error.localizedDescription) }
        }
        pendingActions = accepted
        if !accepted.isEmpty {
            appendMessage(AssistantChatMessage(role: .assistant, text: "已生成 \(accepted.count) 项待核对方案，尚未写入。请逐项确认或取消。", image: nil))
        } else if !reply.operations.isEmpty {
            appendMessage(AssistantChatMessage(role: .system, text: "本轮未执行任何操作。\n" + Array(Set(reasons)).sorted().joined(separator: "\n"), image: nil))
        } else if AssistantActionPolicy.isScheduleEdit(userText) {
            appendMessage(AssistantChatMessage(role: .system, text: "日程尚未修改。请明确要改的日程名称、原日期和新时间；重复日程请说明哪一次。不会用新增日程或用药记录替代。", image: nil))
        } else if ["已记录", "已修改", "已创建", "已为你创建"].contains(where: reply.reply.contains) {
            appendMessage(AssistantChatMessage(role: .system, text: "本轮没有可执行方案，未更改任何记录。请补充明确指令。", image: nil))
        } else {
            appendMessage(AssistantChatMessage(role: .assistant, text: reply.reply.isEmpty ? "请补充具体要求。" : reply.reply, image: nil))
        }
        if !accepted.isEmpty && !reasons.isEmpty {
            appendMessage(AssistantChatMessage(role: .system, text: "另有操作已拦截：\n" + reasons.joined(separator: "\n"), image: nil))
        }
    }
    private func confirm(_ action: PreparedAssistantAction) {
        guard pendingActions.contains(where: { $0.id == action.id }) else { return }
        pendingActions.removeAll { $0.id == action.id }
        do {
            let receipt = try AssistantActionStore.apply(action, userText: pendingUserText, hasImage: pendingHasImage, context: context)
            appendMessage(AssistantChatMessage(role: .system, text: receipt, image: nil))
        } catch {
            appendMessage(AssistantChatMessage(role: .system, text: "未执行：" + error.localizedDescription, image: nil))
        }
    }
}

// MARK: - 日志访问辅助

extension AssistantView {
    /// 今天+明天的服药确认记录(轻量读取)
    var medLogsTodayAll: [MedicationLog] {
        let cutoff = Date().addingDays(-1)
        let descriptor = FetchDescriptor<MedicationLog>(
            predicate: #Predicate { $0.scheduledAt >= cutoff },
            sortBy: [SortDescriptor(\MedicationLog.scheduledAt)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }
    var allLogs: [MedicationLog] { medLogsTodayAll }
}
