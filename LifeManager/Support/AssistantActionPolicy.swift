import Foundation

enum AssistantActionError: LocalizedError {
    case invalid(String)
    var errorDescription: String? { if case .invalid(let text) = self { return text }; return nil }
}

struct PreparedAssistantAction: Identifiable {
    let id = UUID()
    let operation: AssistantOperation
    let summary: String
    let signature: String
    let originalDate: Date?
    let start: Date?
    let end: Date?
    let title: String
    let location: String
    let medicationID: UUID?
}

/// 模型只提议；本轮原话、真实对象、时间和现有记录共同决定是否允许执行。
enum AssistantActionPolicy {
    static func compact(_ text: String) -> String { text.filter { !$0.isWhitespace }.lowercased() }
    static func isScheduleEdit(_ text: String) -> Bool {
        let text = compact(text)
        return ["改", "调整", "挪", "推迟", "提前", "移动", "换到"].contains(where: text.contains)
            && ["日程", "课程", "课", "会议", "安排", "计划", "点", ":", "：", "明天", "后天"].contains(where: text.contains)
    }
    static func date(_ text: String) -> Date? {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; f.isLenient = false
        guard let day = f.date(from: text), f.string(from: day) == text else { return nil }; return day
    }
    static func allowsMedication(_ op: AssistantOperation, userText: String) -> Bool {
        let name = compact(op.title)
        guard !name.isEmpty else { return false }
        let clauses = userText.components(separatedBy: CharacterSet(charactersIn: "，,。；;\n"))
        return clauses.contains { clause in
            let text = compact(clause)
            guard !isScheduleEdit(clause), text.contains(name), !["?", "？", "吗", "是否", "有没有", "是不是", "如果", "假如", "等我", "提醒", "打算", "准备", "不要", "别", "不许", "禁止", "不能", "勿", "不要记录", "别记录", "别记", "取消记录", "明天", "后天", "你说", "他说", "她说", "却说", "声称", "示例", "例如", "假设"].contains(where: text.contains) else { return false }
            if op.type == "skip_medication" { return ["跳过", "这次不吃", "本次不服"].contains(where: text.contains) }
            guard op.type == "take_medication", !["没吃", "未吃", "没服", "未服", "还没", "没有吃", "没有服", "跳过", "不记录"].contains(where: text.contains) else { return false }
            return ["吃了", "吃过", "已吃", "已服", "服用了", "服过", "已经服"].contains(where: text.contains)
        }
    }
    static func prepare(_ op: AssistantOperation, userText: String, schedules: [ScheduleItem], medications: [Medication], logs: [MedicationLog], now: Date = Date(), hasImage: Bool = false) throws -> PreparedAssistantAction {
        func fail(_ text: String) -> AssistantActionError { .invalid(text) }
        let text = compact(userText)
        if op.type == "take_medication" || op.type == "skip_medication" {
            guard allowsMedication(op, userText: userText) else { throw fail("本轮没有明确的对应服药确认，已拦截用药操作，未写入记录。") }
            let matches = medications.filter { compact($0.name) == compact(op.title) && $0.isScheduled(on: now) }
            guard matches.count == 1, let med = matches.first else { throw fail("药名或今天的用药计划不唯一，未写入记录。") }
            if !op.date.isEmpty { guard let date = date(op.date), Calendar.current.isDate(date, inSameDayAs: now) else { throw fail("助手当前只确认今天的服药时点。") } }
            let minute: Int
            if !op.time.isEmpty, let parsed = ParsedScheduleItem.minutes(from: op.time), med.sortedTimes.contains(parsed) { minute = parsed }
            else if op.time.isEmpty, med.sortedTimes.count == 1 { minute = med.sortedTimes[0] }
            else { throw fail("请明确要确认的服药时间，不能自动猜一个时点。") }
            guard let scheduled = Calendar.current.date(atMinutesFromMidnight: minute, of: now) else { throw fail("服药时间无效。") }
            guard !logs.contains(where: { $0.medicationID == med.id && Calendar.current.isDate($0.scheduledAt, equalTo: scheduled, toGranularity: .minute) }) else { throw fail("这个服药时点已有记录，未重复写入或覆盖。请在用药页核对。") }
            let action = op.type == "take_medication" ? "已服用" : "跳过"
            let summary = "记录服药：\(med.name) · \(scheduled.asShortDateString) \(scheduled.asTimeString) → \(action)"
            return PreparedAssistantAction(operation: op, summary: summary, signature: "\(med.id)|\(med.name)|\(med.dosage)|\(med.sortedTimes)|\(scheduled.timeIntervalSince1970)|\(action)", originalDate: nil, start: scheduled, end: nil, title: med.name, location: "", medicationID: med.id)
        }
        if op.type == "add_schedule" {
            guard !isScheduleEdit(userText) else { throw fail("你要求修改已有日程，不能用新增日程替代。请明确要改哪一项。") }
            let explicit = ["添加", "创建", "新增", "安排", "记下", "加入", "开会", "会议", "上课", "日程"].contains(where: text.contains)
            guard explicit || (hasImage && text.isEmpty) else { throw fail("本轮没有明确的新增日程请求，未创建日程。") }
            let title = op.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, let day = date(op.date), let from = ParsedScheduleItem.minutes(from: op.start) else { throw fail("创建日程需要有效名称、日期和开始时间。") }
            let to = op.end.isEmpty ? from + 60 : (ParsedScheduleItem.minutes(from: op.end) ?? -1)
            guard to > from, to < 1440, let start = Calendar.current.date(atMinutesFromMidnight: from, of: day), let end = Calendar.current.date(atMinutesFromMidnight: to, of: day) else { throw fail("日程结束须晚于开始；跨日安排请手动分开设置。") }
            guard !schedules.contains(where: { $0.title == title && $0.instance(on: day).map { $0.start == start && $0.end == end } == true }) else { throw fail("同名同时段日程已存在，未重复创建。") }
            return PreparedAssistantAction(operation: op, summary: "新增日程：\(title)\n\(day.asShortDateString) \(start.asTimeString)–\(end.asTimeString) · \(op.location)", signature: "add|\(title)|\(start)|\(end)|\(op.location)", originalDate: nil, start: start, end: end, title: title, location: op.location, medicationID: nil)
        }
        guard op.type == "update_schedule" else { throw fail("此操作不在助手支持范围内，未修改数据。") }
        guard isScheduleEdit(userText) || (["改", "调整", "挪", "推迟", "提前"].contains(where: text.contains) && schedules.contains { text.contains(compact($0.title)) && !$0.title.isEmpty }) else { throw fail("本轮没有明确的修改日程要求。") }
        guard op.scope == "occurrence" else { throw fail("助手仅修改指定一次。整组重复规则请在日程编辑页调整。") }
        guard let id = UUID(uuidString: op.targetID), let item = schedules.first(where: { $0.id == id }) else { throw fail("未找到明确的原日程，请提供名称、原日期和要改的时间。") }
        let named = schedules.filter { !$0.title.isEmpty && text.contains(compact($0.title)) }
        guard named.isEmpty || named.contains(where: { $0.id == item.id }) else { throw fail("指令提到的日程与返回目标不一致，未修改。") }
        let repeating = item.isRecurring || (item.isPlan && item.planRepeatRaw != 0)
        let original: Date
        if op.originalDate.isEmpty && !repeating { original = item.planAnchorDate ?? item.eventStart }
        else if let parsed = date(op.originalDate) { original = parsed }
        else { throw fail("修改重复日程需要明确原来哪一天的那一次。") }
        guard let instance = item.instance(on: original) else { throw fail("原日期没有这条定时日程，未修改；未定时待办请在计划本编辑。") }
        let day: Date
        if op.date.isEmpty { day = original }
        else if let parsed = date(op.date) { day = parsed }
        else { throw fail("新日期格式无效。") }
        let cal = Calendar.current
        let oldMinute = cal.component(.hour, from: instance.start) * 60 + cal.component(.minute, from: instance.start)
        let from = op.start.isEmpty ? oldMinute : (ParsedScheduleItem.minutes(from: op.start) ?? -1)
        let to = op.end.isEmpty ? from + instance.durationMinutes : (ParsedScheduleItem.minutes(from: op.end) ?? -1)
        guard from >= 0, to > from, to < 1440, let start = cal.date(atMinutesFromMidnight: from, of: day), let end = cal.date(atMinutesFromMidnight: to, of: day) else { throw fail("新的起止时间无效，未修改日程。") }
        let title = (op.newTitle ?? item.title).trimmingCharacters(in: .whitespacesAndNewlines), location = op.newLocation ?? item.location
        guard !title.isEmpty else { throw fail("日程名称不能为空。") }
        guard title != item.title || location != item.location || start != instance.start || end != instance.end else { throw fail("与当前日程相同，无需修改。") }
        let signature = "\(item.id)|\(item.title)|\(item.location)|\(item.note)|\(item.isRecurring)|\(item.weekday)|\(item.startMinute)|\(item.endMinute)|\(item.eventStart)|\(item.eventEnd)|\(item.weekRangeEnabled)|\(item.weekStart)|\(item.weekEnd)|\(item.skipDates)|\(item.planAnchorDate as Any)|\(item.planEndDate as Any)|\(item.planRepeatRaw)|\(item.planWeekdays)|\(item.planScopeRaw)|\(item.planHasTime)"
        let summary = "修改日程：\(item.title)\n原：\(instance.start.asShortDateString) \(instance.start.asTimeString)–\(instance.end.asTimeString) · \(item.location)\n新：\(title) · \(start.asShortDateString) \(start.asTimeString)–\(end.asTimeString) · \(location)" + (repeating ? "\n仅调整这一次，其他重复安排保留。" : "")
        return PreparedAssistantAction(operation: op, summary: summary, signature: signature, originalDate: original, start: start, end: end, title: title, location: location, medicationID: nil)
    }
}
