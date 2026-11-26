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
    // 各新操作的执行草稿(由对应 prepare 分支填充)
    var courseWeekday: Int? = nil
    var courseStartMinute: Int? = nil
    var courseEndMinute: Int? = nil
    var courseWeekRangeEnabled = false
    var courseWeekStart = 0
    var courseWeekEnd = 0
    var planDraft: ScheduleItem? = nil
    var planCompletionDraft: PlanCompletion? = nil
    var mealDraft: MealRecord? = nil
    var medicationDraft: Medication? = nil
    var scheduleDeleteID: UUID? = nil
    var scheduleDeleteOccurrence = false   // true = 仅删指定一次(skipDates)；false = 删除整个条目
    var mealDeleteID: UUID? = nil
    var mealUpdateID: UUID? = nil          // update_meal 的目标餐食
    var planUpdateID: UUID? = nil          // update_plan 的目标计划条目
    var nutritionTargets: NutritionTargetDraft? = nil
    var goalRaw: Int? = nil
    var semesterStartDraft: Date? = nil
    var bmrDraft: BMRSourceDraft? = nil

    init(operation: AssistantOperation, summary: String, signature: String,
         originalDate: Date? = nil, start: Date? = nil, end: Date? = nil,
         title: String = "", location: String = "", medicationID: UUID? = nil,
         courseWeekday: Int? = nil, courseStartMinute: Int? = nil, courseEndMinute: Int? = nil,
         courseWeekRangeEnabled: Bool = false, courseWeekStart: Int = 0, courseWeekEnd: Int = 0,
         planDraft: ScheduleItem? = nil, planCompletionDraft: PlanCompletion? = nil,
         mealDraft: MealRecord? = nil, medicationDraft: Medication? = nil,
         scheduleDeleteID: UUID? = nil, scheduleDeleteOccurrence: Bool = false, mealDeleteID: UUID? = nil,
         mealUpdateID: UUID? = nil, planUpdateID: UUID? = nil,
         nutritionTargets: NutritionTargetDraft? = nil, goalRaw: Int? = nil,
         semesterStartDraft: Date? = nil, bmrDraft: BMRSourceDraft? = nil) {
        self.operation = operation; self.summary = summary; self.signature = signature
        self.originalDate = originalDate; self.start = start; self.end = end
        self.title = title; self.location = location; self.medicationID = medicationID
        self.courseWeekday = courseWeekday; self.courseStartMinute = courseStartMinute; self.courseEndMinute = courseEndMinute
        self.courseWeekRangeEnabled = courseWeekRangeEnabled; self.courseWeekStart = courseWeekStart; self.courseWeekEnd = courseWeekEnd
        self.planDraft = planDraft; self.planCompletionDraft = planCompletionDraft
        self.mealDraft = mealDraft; self.medicationDraft = medicationDraft
        self.scheduleDeleteID = scheduleDeleteID; self.scheduleDeleteOccurrence = scheduleDeleteOccurrence; self.mealDeleteID = mealDeleteID
        self.mealUpdateID = mealUpdateID; self.planUpdateID = planUpdateID
        self.nutritionTargets = nutritionTargets; self.goalRaw = goalRaw
        self.semesterStartDraft = semesterStartDraft; self.bmrDraft = bmrDraft
    }
}

struct NutritionTargetDraft {
    var protein: Double
    var carbs: Double
    var fat: Double
}

struct BMRSourceDraft {
    var source: Int
    var value: Double?
}

/// 模型只提议；本轮原话、真实对象、时间和现有记录共同决定是否允许执行。
enum AssistantActionPolicy {
    static func compact(_ text: String) -> String { text.filter { !$0.isWhitespace }.lowercased() }

    /// 2026-11-04 用户决策:所有操作一律先出方案卡、确认后才执行,不再有直接执行的自动层。
    /// 保留函数以兼容调用点;新增操作类型默认走确认层。
    static func isAutoExecutable(_ type: String) -> Bool { false }
    static func isScheduleEdit(_ text: String) -> Bool {
        let text = compact(text)
        return ["改", "调整", "挪", "推迟", "提前", "移动", "换到"].contains(where: text.contains)
            && ["日程", "课程", "课", "会议", "安排", "计划", "点", ":", "：", "明天", "后天"].contains(where: text.contains)
    }
    /// 删除意图门:原话须含删除动词,且非否定式(如"不要删/别删/先不删")。
    static func isScheduleDelete(_ text: String) -> Bool {
        let text = compact(text)
        guard ["删除", "删掉", "删了", "删去", "去掉", "移除", "取消安排"].contains(where: text.contains) else { return false }
        return !["不要删", "别删", "不许删", "不能删", "先不删", "不用删", "取消删除"].contains(where: text.contains)
    }
    /// 通用删除意图门(用药/饮食等):复用删除动词+否定式排除。
    static func hasDeleteIntent(_ text: String) -> Bool { isScheduleDelete(text) }
    /// 整组删除授权词:用户原话须明确指向整个重复系列,仅删一次的安全默认不适用。
    static func hasSeriesDeleteAuth(_ text: String) -> Bool {
        let text = compact(text)
        return ["整组", "整个", "所有", "全部", "每次", "系列"].contains(where: text.contains)
    }
    /// 从用户原话解析可验证的显式日期(今天/今日/明天/后天/大后天/M月d日(号)/yyyy-MM-dd)。
    /// 星期几等弱表达不参与判定;解析不出任何日期返回空(调用方据此拒绝"指定一次"类操作)。
    static func userStatedDates(in text: String, now: Date, calendar: Calendar = .current) -> [Date] {
        var rest = compact(text)
        var dates: [Date] = []
        func add(_ day: Date) { dates.append(calendar.startOfDay(for: day)) }
        if let r = rest.range(of: "大后天") { rest.removeSubrange(r); add(now.addingDays(3)) }
        if rest.contains("今天") || rest.contains("今日") { add(now) }
        if rest.contains("明天") { add(now.addingDays(1)) }
        if rest.contains("后天") { add(now.addingDays(2)) }
        if let iso = try? NSRegularExpression(pattern: "(\\d{4})-(\\d{2})-(\\d{2})") {
            for m in iso.matches(in: rest, range: NSRange(rest.startIndex..., in: rest)) {
                guard let range = Range(m.range, in: rest) else { continue }
                if let d = date(String(rest[range])) { add(d) }
            }
        }
        if let md = try? NSRegularExpression(pattern: "(\\d{1,2})月(\\d{1,2})[日号]") {
            for m in md.matches(in: rest, range: NSRange(rest.startIndex..., in: rest)) {
                guard let range = Range(m.range, in: rest) else { continue }
                let parts = rest[range].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                guard parts.count == 2, let month = parts.first, (1...12).contains(month), let day = parts.last, (1...31).contains(day) else { continue }
                var comps = DateComponents()
                comps.year = calendar.component(.year, from: now); comps.month = month; comps.day = day
                if let d = calendar.date(from: comps) { add(d) }
            }
        }
        return dates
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
    static func prepare(_ op: AssistantOperation, userText: String, schedules: [ScheduleItem], medications: [Medication], logs: [MedicationLog], meals: [MealRecord] = [], planCompletions: [PlanCompletion] = [], now: Date = Date(), hasImage: Bool = false) throws -> PreparedAssistantAction {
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
        // ===== 全模块操作(新增/记录/设置类由 App 直接执行;删除类走确认) =====
        if op.type == "add_course" {
            guard !isScheduleEdit(userText) else { throw fail("你要求修改已有日程，不能用新增课程替代。") }
            let title = op.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, (1...7).contains(op.weekdays.first ?? op.weekStart) || (1...7).contains(op.weekdays.first ?? 1) else { throw fail("创建课程需要名称与星期(周一=1)。") }
            let weekday = op.weekdays.first ?? 1
            guard (1...7).contains(weekday), let from = ParsedScheduleItem.minutes(from: op.start) else { throw fail("课程需要有效的开始时间。") }
            let to = op.end.isEmpty ? from + 60 : (ParsedScheduleItem.minutes(from: op.end) ?? -1)
            guard to > from, to < 1440 else { throw fail("课程结束须早于开始次日；请拆成两天。") }
            let item = ScheduleItem()
            item.title = title; item.isRecurring = true; item.weekday = weekday
            item.startMinute = from; item.endMinute = to; item.location = op.location
            item.kind = .course; item.source = .manual
            var summary = "新增课程：\(title) 每\(AppFormat.weekdayName(weekday)) \(op.start)–\(op.end)\(op.location.isEmpty ? "" : " · \(op.location)")"
            if op.weekStart > 0, op.weekEnd >= op.weekStart {
                item.weekRangeEnabled = true; item.weekStart = op.weekStart; item.weekEnd = op.weekEnd
                if ScheduleItem.semesterStart == nil {
                    let monday = PlannerEngine.weekStart(now).addingDays(-(op.weekStart - 1) * 7)
                    ScheduleItem.setSemesterStart(monday)
                    summary += "\n(已自动设置学期第一周为 \(monday.asShortDateString)，可在日程 + 菜单调整。)"
                } else {
                    summary += "\n周次：第\(op.weekStart)–\(op.weekEnd)周"
                }
            }
            return PreparedAssistantAction(operation: op, summary: summary, signature: "add_course|\(title)|\(weekday)|\(from)|\(to)|\(item.weekRangeEnabled)|\(item.weekStart)|\(item.weekEnd)", originalDate: nil, start: nil, end: nil, title: title, location: op.location, medicationID: nil, courseWeekday: weekday, courseStartMinute: from, courseEndMinute: to, courseWeekRangeEnabled: item.weekRangeEnabled, courseWeekStart: item.weekStart, courseWeekEnd: item.weekEnd)
        }
        if op.type == "add_plan" {
            let title = op.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { throw fail("计划需要名称。") }
            let rule = ["once", "daily", "weekly"].contains(op.repeatRule) ? op.repeatRule : "once"
            let weekdays = op.weekdays.filter { (1...7).contains($0) }
            guard rule != "weekly" || !weekdays.isEmpty else { throw fail("每周计划需要指定星期几(1-7)。") }
            let anchor = date(op.date) ?? now.startOfDay
            var hasTime = op.hasTime
            let from = ParsedScheduleItem.minutes(from: op.start) ?? -1
            let to = ParsedScheduleItem.minutes(from: op.end) ?? -1
            if op.start.isEmpty || from < 0 || to <= from || to >= 1440 { hasTime = false }
            let item = ScheduleItem()
            item.title = title; item.isPlan = true; item.planScopeRaw = 0
            item.planRepeatRaw = rule == "daily" ? 1 : (rule == "weekly" ? 2 : 0)
            item.planWeekdays = weekdays.sorted(); item.planAnchorDate = anchor.startOfDay
            item.planHasTime = hasTime
            if hasTime {
                item.startMinute = from; item.endMinute = to
                item.eventStart = Calendar.current.date(bySettingHour: from / 60, minute: from % 60, second: 0, of: anchor) ?? anchor
                item.eventEnd = Calendar.current.date(bySettingHour: to / 60, minute: to % 60, second: 0, of: anchor) ?? anchor
            }
            item.note = op.note; item.location = op.location; item.source = .manual
            let timeText = hasTime ? " \(op.start)–\(op.end)" : ""
            let repeatText = rule == "once" ? anchor.asShortDateString : (rule == "daily" ? "每天" : "每周" + weekdays.map(AppFormat.weekdayName).joined(separator: "、"))
            return PreparedAssistantAction(operation: op, summary: "新增计划：\(title)\n\(repeatText)\(timeText)\(op.note.isEmpty ? "" : "\n备注:\(op.note)")", signature: "add_plan|\(title)|\(rule)|\(weekdays.sorted())|\(hasTime)|\(from)|\(to)|\(anchor.timeIntervalSince1970)", originalDate: nil, start: nil, end: nil, title: title, location: op.location, medicationID: nil, planDraft: item)
        }
        if op.type == "complete_plan" || op.type == "uncomplete_plan" {
            let title = op.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let target = date(op.date) ?? now.startOfDay
            let plans = schedules.filter { $0.isPlan }
            let matches = plans.filter { compact($0.title) == compact(title) || (compact($0.title).contains(compact(title)) && !compact(title).isEmpty) }
            guard matches.count == 1, let plan = matches.first, plan.planRepeatRaw != 0 || Calendar.current.isDate(plan.planAnchorDate ?? target, inSameDayAs: target) else {
                throw fail(matches.isEmpty ? "没有找到名为“\(title)”的计划。" : "同名计划不唯一，请在计划本中操作。")
            }
            let period = PlannerEngine.period(for: plan, on: target)
            let done = PlannerEngine.completed(plan, on: target, records: planCompletions)
            let willComplete = op.type == "complete_plan"
            guard willComplete != done else { throw fail(willComplete ? "该计划此周期已标记完成。" : "该计划此周期尚未标记完成。") }
            let actionText = willComplete ? "已标记完成" : "已取消完成"
            let completionDraft = willComplete ? PlanCompletion(itemID: plan.id, periodDate: period, scopeRaw: plan.planScopeRaw) : PlanCompletion(itemID: plan.id, periodDate: period, scopeRaw: plan.planScopeRaw)
            return PreparedAssistantAction(operation: op, summary: "计划“\(plan.title)” \(period.asShortDateString) → \(actionText)", signature: "plan|\(plan.id)|\(period.timeIntervalSince1970)|\(willComplete)", originalDate: nil, start: nil, end: nil, title: plan.title, location: "", medicationID: nil, planCompletionDraft: completionDraft)
        }
        if op.type == "add_meal" {
            guard !op.foods.isEmpty else { throw fail("记录饮食需要 foods 食物明细数组。") }
            let cal = Calendar.current
            let day = op.date.isEmpty ? now : (date(op.date) ?? now)
            let typeMap = ["breakfast": MealType.breakfast, "lunch": MealType.lunch, "dinner": MealType.dinner, "snack": MealType.snack]
            let mealType = typeMap[op.mealType.lowercased()] ?? (cal.component(.hour, from: now) < 10 ? .breakfast : (cal.component(.hour, from: now) < 14 ? .lunch : (cal.component(.hour, from: now) < 21 ? .dinner : .snack)))
            let record = MealRecord()
            record.date = day; record.mealType = mealType
            record.items = op.foods.map { FoodItem(name: $0.name, kcal: max(0, $0.kcal), protein: max(0, $0.protein), carbs: max(0, $0.carbs), fat: max(0, $0.fat)) }
            let total = record.totalKcal
            return PreparedAssistantAction(operation: op, summary: "新增\(mealType.displayName)：\(op.foods.map { $0.name }.joined(separator: "、"))\n合计 \(total.kcalText) 千卡(蛋白 \(record.totalProtein.smartText)g / 碳水 \(record.totalCarbs.smartText)g / 脂肪 \(record.totalFat.smartText)g)\n\(day.asShortDateString)", signature: "add_meal|\(day.timeIntervalSince1970)|\(mealType.rawValue)|\(record.itemsData as Any)", originalDate: nil, start: nil, end: nil, title: op.foods.map { $0.name }.joined(separator: "、"), location: op.place, medicationID: nil, mealDraft: record)
        }
        if op.type == "add_medication" {
            let title = op.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { throw fail("用药计划需要药名。") }
            guard !medications.contains(where: { compact($0.name) == compact(title) }) else { throw fail("“\(title)”已存在，未重复创建；如需调整请在用药页编辑。") }
            let times = op.times.filter { ParsedScheduleItem.minutes(from: $0) != nil }
            guard !times.isEmpty else { throw fail("用药计划需要至少一个有效服药时点(HH:mm)。") }
            let cycle: Int
            let weekdays: [Int]
            let interval: Int
            switch op.repeatRule {
            case "weekly":
                cycle = MedicationCycle.weekdays.rawValue
                weekdays = op.weekdays.filter { (1...7).contains($0) }
                guard !weekdays.isEmpty else { throw fail("每周用药需要指定星期几。") }
                interval = 2
            case "interval":
                cycle = MedicationCycle.interval.rawValue
                weekdays = []
                interval = max(op.intervalDays, 2)
            default:
                cycle = MedicationCycle.daily.rawValue; weekdays = []; interval = 2
            }
            let med = Medication()
            med.name = title; med.dosage = op.dosage
            med.timesMinutes = times.compactMap { ParsedScheduleItem.minutes(from: $0) }
            med.cycleRaw = cycle; med.weekdays = weekdays; med.intervalDays = interval
            med.note = op.note
            return PreparedAssistantAction(operation: op, summary: "新增用药：\(title) \(med.dosage)\n\(med.cycleText) \(med.timesText)\n保存后将同步每日提醒", signature: "add_medication|\(title)|\(cycle)|\(med.timesMinutes)|\(weekdays)|\(interval)", originalDate: nil, start: nil, end: nil, title: title, location: "", medicationID: med.id, medicationDraft: med)
        }
        if op.type == "set_nutrition_targets" {
            guard op.protein >= 0, op.carbs >= 0, op.fat >= 0, op.protein + op.carbs + op.fat > 0 else {
                throw fail("设置营养素目标需要蛋白/碳水/脂肪克数(克/天)。")
            }
            return PreparedAssistantAction(operation: op, summary: "设置营养素目标：蛋白 \(op.protein.smartText)g / 碳水 \(op.carbs.smartText)g / 脂肪 \(op.fat.smartText)g(克/天)", signature: "set_target|\(op.protein)|\(op.carbs)|\(op.fat)", originalDate: nil, start: nil, end: nil, title: "", location: "", medicationID: nil, nutritionTargets: NutritionTargetDraft(protein: op.protein, carbs: op.carbs, fat: op.fat))
        }
        if op.type == "set_goal" {
            let map = ["lose": NutritionGoal.lose, "maintain": NutritionGoal.maintain, "gain": NutritionGoal.gain]
            guard let goal = map[op.goal.lowercased()] else { throw fail("目标须为 lose/maintain/gain 之一。") }
            return PreparedAssistantAction(operation: op, summary: "设置目标：\(goal.displayName)", signature: "set_goal|\(goal.rawValue)", originalDate: nil, start: nil, end: nil, title: "", location: "", medicationID: nil, goalRaw: goal.rawValue)
        }
        if op.type == "set_semester_start" {
            guard let day = date(op.date) else { throw fail("学期第一周需要有效日期。") }
            return PreparedAssistantAction(operation: op, summary: "设置学期第一周：\(day.startOfWeek.asShortDateString)(周一)", signature: "set_semester|\(day.startOfWeek.timeIntervalSince1970)", originalDate: nil, start: nil, end: nil, title: "", location: "", medicationID: nil, semesterStartDraft: day.startOfWeek)
        }
        if op.type == "set_bmr_source" {
            let map = ["health": 0, "formula": 1, "measured": 2]
            guard let source = map[op.bmrSource.lowercased()] else { throw fail("基础代谢来源须为 health/formula/measured。") }
            var summary = "基础代谢来源：\(source == 0 ? "健康数据" : (source == 1 ? "公式" : "医院实测"))"
            if source == 2 {
                guard op.measuredBMR > 0 else { throw fail("医院实测来源需要提供实测 BMR 值(kcal/天)。") }
                summary += " · \(op.measuredBMR.kcalText) 千卡/天"
            }
            return PreparedAssistantAction(operation: op, summary: summary, signature: "set_bmr|\(source)|\(op.measuredBMR)", originalDate: nil, start: nil, end: nil, title: "", location: "", medicationID: nil, bmrDraft: BMRSourceDraft(source: source, value: source == 2 ? op.measuredBMR : nil))
        }
        if op.type == "delete_medication" {
            guard hasDeleteIntent(userText) else { throw fail("本轮没有明确的删除用药要求，未删除。") }
            let title = op.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, text.contains(compact(title)) else { throw fail("请明确说出要删除的药名，且与目标一致，未删除。") }
            let matches = medications.filter { compact($0.name) == compact(title) }
            guard matches.count == 1, let med = matches.first else { throw fail(matches.isEmpty ? "没有找到“\(title)”的用药计划。" : "同名药物不唯一，请在用药页手动删除。") }
            return PreparedAssistantAction(operation: op, summary: "删除用药：\(med.name)(\(med.cycleText) \(med.timesText))\n保存后将移除其每日提醒", signature: "del_med|\(med.id)|\(med.timesMinutes)", originalDate: nil, start: nil, end: nil, title: med.name, location: "", medicationID: med.id, medicationDraft: nil)
        }
        if op.type == "delete_meal" {
            guard hasDeleteIntent(userText) else { throw fail("本轮没有明确的删除饮食要求，未删除。") }
            let cal = Calendar.current
            let typeMap = ["breakfast": MealType.breakfast, "lunch": MealType.lunch, "dinner": MealType.dinner, "snack": MealType.snack]
            // 餐次:必须为合法枚举,且原话含对应餐次词;未知餐次拒绝,不回退任意餐次
            guard let mealType = typeMap[op.mealType.lowercased()] else { throw fail("删除饮食需要明确餐次(早餐/午餐/晚餐/加餐)，未删除。") }
            let mealKeywords = ["breakfast": ["早餐", "早饭", "早点"], "lunch": ["午餐", "午饭", "中饭"], "dinner": ["晚餐", "晚饭"], "snack": ["加餐", "零食", "点心"]]
            guard mealKeywords[op.mealType.lowercased()]?.contains(where: text.contains) == true else { throw fail("要删除的餐次须与原话一致，未删除。") }
            // 日期:必须有效且与原话显式日期一致;非法日期一律拒绝,不回退今天
            let userDates = userStatedDates(in: userText, now: now)
            let target: Date
            if let d = date(op.date) {
                guard userDates.contains(where: { cal.isDate($0, inSameDayAs: d) }) else { throw fail("要删除的日期须与原话明确的日期一致，未删除。") }
                target = d
            } else if userDates.count == 1 {
                target = userDates[0]
            } else { throw fail("删除饮食需要明确的日期(如今天/M月d日)，日期无效或不明确，未删除。") }
            let matches = meals.filter { cal.isDate($0.date, inSameDayAs: target) && $0.mealType == mealType }
            guard matches.count == 1, let meal = matches.first else {
                throw fail(matches.isEmpty ? "该日期该餐次没有匹配的饮食记录。" : "该日期同餐次有多条记录，请在饮食页手动删除。")
            }
            return PreparedAssistantAction(operation: op, summary: "删除饮食：\(meal.mealType.displayName) \(meal.date.asShortDateString) \(meal.totalKcal.kcalText) 千卡", signature: "del_meal|\(meal.id)|\(meal.date.timeIntervalSince1970)", originalDate: nil, start: nil, end: nil, title: "", location: "", medicationID: nil, mealDeleteID: meal.id)
        }
        if op.type == "update_medication" {
            guard let id = UUID(uuidString: op.targetID), let med = medications.first(where: { $0.id == id }) else {
                throw fail("修改用药需要 targetID(从用药列表原样取)。")
            }
            guard !med.name.isEmpty, text.contains(compact(med.name)) else { throw fail("请明确说出要修改的药名(与目标一致)，未修改。") }
            let newTimes = op.times.isEmpty ? med.timesMinutes : op.times.compactMap { ParsedScheduleItem.minutes(from: $0) }
            guard !newTimes.isEmpty else { throw fail("新的服药时点无效(HH:mm)，未修改。") }
            let newName = (op.newTitle?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? med.name
            let newDosage = op.dosage.isEmpty ? med.dosage : op.dosage.trimmingCharacters(in: .whitespacesAndNewlines)
            let newNote = op.note.isEmpty ? med.note : op.note
            var newCycle = med.cycleRaw, newWeekdays = med.weekdays, newInterval = med.intervalDays
            switch op.repeatRule {
            case "daily": newCycle = MedicationCycle.daily.rawValue; newWeekdays = []; newInterval = 2
            case "weekly":
                let wd = op.weekdays.filter { (1...7).contains($0) }
                guard !wd.isEmpty else { throw fail("每周用药需要指定星期几，未修改。") }
                newCycle = MedicationCycle.weekdays.rawValue; newWeekdays = wd.sorted(); newInterval = 2
            case "interval": newCycle = MedicationCycle.interval.rawValue; newWeekdays = []; newInterval = max(op.intervalDays, 2)
            case "": break
            default: throw fail("用药周期须为 daily/weekly/interval，未修改。")
            }
            let changed = newName != med.name || newDosage != med.dosage || newNote != med.note
                || newTimes != med.timesMinutes || newCycle != med.cycleRaw || newWeekdays != med.weekdays || newInterval != med.intervalDays
            guard changed else { throw fail("与当前用药计划相同，无需修改。") }
            let draft = Medication()
            draft.name = newName; draft.dosage = newDosage; draft.timesMinutes = newTimes
            draft.cycleRaw = newCycle; draft.weekdays = newWeekdays; draft.intervalDays = newInterval; draft.note = newNote
            let summary = "修改用药：\(med.name)\n原：\(med.cycleText) \(med.timesText)\(med.dosage.isEmpty ? "" : " · \(med.dosage)")\n新：\(draft.cycleText) \(draft.timesText)\(draft.dosage.isEmpty ? "" : " · \(draft.dosage)")(整组生效)\n保存后将重新同步每日提醒。"
            let signature = "upd_med|\(med.id)|\(med.timesMinutes)|\(med.cycleRaw)|\(med.weekdays)|\(med.intervalDays)|\(med.dosage)|\(draft.timesMinutes)|\(draft.cycleRaw)|\(draft.weekdays)|\(draft.intervalDays)|\(draft.dosage)|\(newName)"
            return PreparedAssistantAction(operation: op, summary: summary, signature: signature, originalDate: nil, start: nil, end: nil, title: med.name, location: "", medicationID: med.id, medicationDraft: draft)
        }
        if op.type == "update_meal" {
            guard let id = UUID(uuidString: op.targetID), let meal = meals.first(where: { $0.id == id }) else {
                throw fail("修改饮食需要 targetID(从饮食记录原样取)。")
            }
            let cal = Calendar.current
            let typeMap = ["breakfast": MealType.breakfast, "lunch": MealType.lunch, "dinner": MealType.dinner, "snack": MealType.snack]
            let newType = typeMap[op.mealType.lowercased()] ?? meal.mealType
            let newDate = op.date.isEmpty ? meal.date : (date(op.date) ?? meal.date)
            let newItems: [FoodItem] = op.foods.isEmpty ? meal.items : op.foods.map { FoodItem(name: $0.name, portion: $0.portion, kcal: max(0, $0.kcal), protein: max(0, $0.protein), carbs: max(0, $0.carbs), fat: max(0, $0.fat)) }
            guard !newItems.isEmpty else { throw fail("修改饮食需要有效的食物明细，未修改。") }
            let fingerprint = { (items: [FoodItem]) in items.map { "\($0.name)|\($0.kcal)|\($0.protein)|\($0.carbs)|\($0.fat)" } }
            let changed = newType != meal.mealType || !cal.isDate(newDate, inSameDayAs: meal.date) || fingerprint(newItems) != fingerprint(meal.items)
            guard changed else { throw fail("与当前饮食记录相同，无需修改。") }
            let draft = MealRecord()
            draft.date = newDate; draft.mealType = newType; draft.items = newItems
            let total = newItems.reduce(0.0) { $0 + $1.kcal }
            let oldText = meal.items.map { "\($0.name) \($0.kcal.kcalText)千卡" }.joined(separator: "、")
            let newText = newItems.map { "\($0.name) \($0.kcal.kcalText)千卡" }.joined(separator: "、")
            let summary = "修改饮食：\(meal.mealType.displayName) \(meal.date.asShortDateString)\n原：\(oldText.isEmpty ? "待补充摄入" : oldText)\n新：\(newType.displayName) \(newDate.asShortDateString)\n\(newText)\n合计 \(total.kcalText) 千卡"
            return PreparedAssistantAction(operation: op, summary: summary, signature: "upd_meal|\(meal.id)|\(meal.itemsData as Any)|\(newType.rawValue)|\(newDate.timeIntervalSince1970)", originalDate: nil, start: nil, end: nil, title: "", location: "", medicationID: nil, mealDraft: draft, mealUpdateID: meal.id)
        }
        if op.type == "update_plan" {
            guard let id = UUID(uuidString: op.targetID), let plan = schedules.first(where: { $0.id == id && $0.isPlan }) else {
                throw fail("修改计划需要 targetID(从计划列表原样取)。")
            }
            let newName = (op.newTitle?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            guard text.contains(compact(plan.title)) || (newName.map { text.contains(compact($0)) } == true) else {
                throw fail("请明确说出要修改的计划名称，未修改。")
            }
            let rule = ["once", "daily", "weekly"].contains(op.repeatRule) ? op.repeatRule : ""
            var newRepeat = plan.planRepeatRaw, newWeekdays = plan.planWeekdays
            if rule == "daily" { newRepeat = 1; newWeekdays = [] }
            else if rule == "weekly" {
                let wd = op.weekdays.filter { (1...7).contains($0) }
                guard !wd.isEmpty else { throw fail("每周计划需要指定星期几，未修改。") }
                newRepeat = 2; newWeekdays = wd.sorted()
            } else if rule == "once" { newRepeat = 0; newWeekdays = [] }
            let from = ParsedScheduleItem.minutes(from: op.start) ?? plan.startMinute
            let to = ParsedScheduleItem.minutes(from: op.end) ?? plan.endMinute
            var newHasTime = plan.planHasTime
            if !op.start.isEmpty || !op.end.isEmpty {
                guard from >= 0, to > from, to < 1440 else { throw fail("新的计划时间无效(结束须晚于开始)，未修改。") }
                newHasTime = true
            }
            let newTitle = newName ?? plan.title
            let newNote = op.note.isEmpty ? plan.note : op.note
            let changed = newTitle != plan.title || newNote != plan.note || newRepeat != plan.planRepeatRaw || newWeekdays != plan.planWeekdays
                || newHasTime != plan.planHasTime || (newHasTime && (from != plan.startMinute || to != plan.endMinute))
            guard changed else { throw fail("与当前计划相同，无需修改。") }
            let draft = ScheduleItem()
            draft.title = newTitle; draft.note = newNote
            draft.isPlan = true; draft.planScopeRaw = plan.planScopeRaw
            draft.planRepeatRaw = newRepeat; draft.planWeekdays = newWeekdays; draft.planHasTime = newHasTime
            if newHasTime {
                draft.startMinute = from; draft.endMinute = to
                let anchor = plan.planAnchorDate ?? now.startOfDay
                draft.eventStart = Calendar.current.date(bySettingHour: from / 60, minute: from % 60, second: 0, of: anchor) ?? anchor
                draft.eventEnd = Calendar.current.date(bySettingHour: to / 60, minute: to % 60, second: 0, of: anchor) ?? anchor
            }
            let ruleText = newRepeat == 1 ? "每天" : (newRepeat == 2 ? "每周" + newWeekdays.map(AppFormat.weekdayName).joined(separator: "、") : "单次")
            let timeText = newHasTime ? " \(String(format: "%02d:%02d", from / 60, from % 60))–\(String(format: "%02d:%02d", to / 60, to % 60))" : ""
            let summary = "修改计划：\(plan.title)\n原：\(PlannerEngine.description(plan))\n新：\(ruleText)\(timeText)\(newTitle == plan.title ? "" : "\n名称改为：\(newTitle)")\n整组生效：该计划的所有重复安排都会更新。"
            let signature = "upd_plan|\(plan.id)|\(plan.title)|\(plan.planRepeatRaw)|\(plan.planWeekdays)|\(plan.startMinute)|\(plan.endMinute)|\(newTitle)|\(newRepeat)|\(newWeekdays)|\(newHasTime)|\(from)|\(to)|\(newNote)"
            return PreparedAssistantAction(operation: op, summary: summary, signature: signature, originalDate: nil, start: nil, end: nil, title: newTitle, location: plan.location, medicationID: nil, planDraft: draft, planUpdateID: plan.id)
        }
        if op.type == "delete_schedule" {
            guard isScheduleDelete(userText) else { throw fail("本轮没有明确的删除日程要求，未删除。") }
            guard let id = UUID(uuidString: op.targetID), let item = schedules.first(where: { $0.id == id }) else {
                throw fail("删除日程需要明确的 targetID(从日程列表原样取)。")
            }
            guard !item.title.isEmpty, text.contains(compact(item.title)) else {
                throw fail("请明确说出要删除的日程名称(当前名称与目标不一致)，未删除。")
            }
            let named = schedules.filter { !$0.title.isEmpty && text.contains(compact($0.title)) }
            guard named.contains(where: { $0.id == item.id }) else { throw fail("指令提到的日程与待删除目标不一致，未删除。") }
            let repeating = item.isRecurring || (item.isPlan && item.planRepeatRaw != 0)
            if op.scope == "series" {
                guard repeating else { throw fail("单次日程只有一次，无需按系列删除；请按单次删除。") }
                guard hasSeriesDeleteAuth(userText) else {
                    throw fail("删除整个重复系列需要明确说明(如“删除整组/所有周次”)；未授权整组，未删除。")
                }
                let sameName = schedules.filter { compact($0.title) == compact(item.title) }
                guard sameName.count == 1 else { throw fail("同名日程不唯一，整组删除范围不明，请在日程页手动删除。") }
                let rangeText = item.weekRangeEnabled ? "（第\(item.weekStart)–\(item.weekEnd)周）" : "（所有周次）"
                return PreparedAssistantAction(operation: op, summary: "删除日程：\(item.title)\n范围：整个重复系列\(rangeText)\n确认后将整组删除，不可恢复。", signature: "del_sched|\(item.id)|\(item.title)|series|\(item.eventStart)", originalDate: nil, start: nil, end: nil, title: item.title, location: item.location, medicationID: nil, scheduleDeleteID: item.id, scheduleDeleteOccurrence: false)
            }
            // scope=occurrence(默认):重复日程仅删指定一次;单次日程删除整个条目(仅此一次)
            if !repeating {
                let sameName = schedules.filter { compact($0.title) == compact(item.title) }
                if sameName.count > 1 {
                    // 同名不能唯一确定:须用户原话的日期表达式恰好唯一命中目标所在日
                    let userDates = userStatedDates(in: userText, now: now)
                    let onDay = sameName.filter { s in userDates.contains(where: { Calendar.current.isDate(s.eventStart, inSameDayAs: $0) }) }
                    guard onDay.count == 1, onDay[0].id == item.id else {
                        throw fail("同名日程不唯一，无法确定要删除哪一条；请说明是哪一天(如今天/M月d日)或在日程页手动删除。")
                    }
                }
                let day = item.eventStart
                return PreparedAssistantAction(operation: op, summary: "删除日程：\(item.title)\n\(day.asShortDateString) \(day.asTimeString)–\(item.eventEnd.asTimeString) · 单次日程", signature: "del_sched|\(item.id)|\(item.title)|once|\(item.eventStart)", originalDate: nil, start: nil, end: nil, title: item.title, location: item.location, medicationID: nil, scheduleDeleteID: item.id, scheduleDeleteOccurrence: false)
            }
            guard let parsed = date(op.originalDate), let inst = item.instance(on: parsed), Calendar.current.isDate(inst.start, inSameDayAs: parsed) else {
                throw fail("删除重复日程的指定一次需要明确哪一天(originalDate 从日程列表原样取)，未删除。")
            }
            // 模型填的日期必须与用户原话明确提到的日期一致;用户没说日期就不允许指定一次
            let userDates = userStatedDates(in: userText, now: now)
            guard userDates.contains(where: { Calendar.current.isDate($0, inSameDayAs: parsed) }) else {
                throw fail("要删除哪一天须与你原话中明确的日期(如今天/明天/M月d日)一致；当前无法确认，未删除。")
            }
            // 同名日程在目标当天有实例的必须唯一且即目标,否则模型可能选错对象
            let sameNameOnDay = schedules.filter { compact($0.title) == compact(item.title) && $0.instance(on: parsed) != nil }
            guard sameNameOnDay.count == 1, sameNameOnDay[0].id == item.id else {
                throw fail("同名日程在同一天不唯一，无法确定要删除哪一条，请追问或在日程页手动删除。")
            }
            guard !item.skipDates.contains(where: { Calendar.current.isDate($0, inSameDayAs: parsed) }) else {
                throw fail("这一天的安排已是跳过状态，未重复处理。")
            }
            return PreparedAssistantAction(operation: op, summary: "删除日程：\(item.title)\n仅 \(parsed.asShortDateString) 这一次(原 \(inst.start.asTimeString)–\(inst.end.asTimeString))，其他周次保留。", signature: "del_sched|\(item.id)|\(item.title)|occ|\(parsed.timeIntervalSince1970)", originalDate: parsed, start: nil, end: nil, title: item.title, location: item.location, medicationID: nil, scheduleDeleteID: item.id, scheduleDeleteOccurrence: true)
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
