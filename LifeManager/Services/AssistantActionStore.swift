import Foundation
import SwiftData

@MainActor
enum AssistantActionStore {
    /// - Parameters:
    ///   - commit: 提交动作；nil = 默认 context.save()。测试用注入抛错来验证“保存失败 → 回滚且无副作用”。
    static func apply(_ proposed: PreparedAssistantAction, userText: String, hasImage: Bool, context: ModelContext, now: Date = Date(), commit: (() throws -> Void)? = nil) throws -> String {
        // ===== 阶段 0：读取 + 校验（尚未做任何变更，此阶段抛错无需回滚） =====
        let schedules = try context.fetch(FetchDescriptor<ScheduleItem>())
        let medications = try context.fetch(FetchDescriptor<Medication>())
        let logs = try context.fetch(FetchDescriptor<MedicationLog>())
        let meals = try context.fetch(FetchDescriptor<MealRecord>())
        let planCompletions = try context.fetch(FetchDescriptor<PlanCompletion>())
        let action = try AssistantActionPolicy.prepare(proposed.operation, userText: userText, schedules: schedules, medications: medications, logs: logs, meals: meals, planCompletions: planCompletions, now: now, hasImage: hasImage)
        guard action.signature == proposed.signature && action.summary == proposed.summary else { throw AssistantActionError.invalid("记录已变化，原方案未执行，请重新发送指令并核对。") }
        let op = action.operation

        // ===== 阶段 1：DB 变更 + 提交（整体在回滚边界内：阶段内任何抛错 → rollback，不留半套修改） =====
        // 副作用（文件删除 / 通知同步 / 偏好设置）一律延后到提交成功之后的阶段 2。
        // 阶段内不再有 try fetch：计划完成记录用阶段 0 快照，设置类操作只捕获草稿不落盘。
        var pendingFileDeletions: [String] = []
        var needsNotificationSync = false
        var deletedMedicationID: UUID?
        var pendingNutritionTargets: NutritionTargetDraft?
        var pendingGoalRaw: Int?
        var pendingSemesterStart: Date?
        var pendingBMR: BMRSourceDraft?

        do {
            if op.type == "add_schedule", let start = action.start, let end = action.end {
                context.insert(ScheduleItem.makeOneOff(title: action.title, start: start, durationMinutes: Int(end.timeIntervalSince(start) / 60), location: action.location))
            } else if op.type == "update_schedule", let item = schedules.first(where: { $0.id.uuidString.lowercased() == op.targetID.lowercased() }), let start = action.start, let end = action.end, let original = action.originalDate {
                if item.isRecurring || (item.isPlan && item.planRepeatRaw != 0) {
                    let copy = ScheduleItem.makeOneOff(title: action.title, start: start, durationMinutes: Int(end.timeIntervalSince(start) / 60), location: action.location, kind: item.kind, colorHex: item.colorHex)
                    copy.note = item.note; copy.source = item.source
                    if item.isPlan {
                        copy.isPlan = true; copy.planHasTime = true; copy.planAnchorDate = start.startOfDay
                        copy.startMinute = Calendar.current.component(.hour, from: start) * 60 + Calendar.current.component(.minute, from: start)
                        copy.endMinute = Calendar.current.component(.hour, from: end) * 60 + Calendar.current.component(.minute, from: end)
                        for log in planCompletions where log.itemID == item.id && log.scopeRaw == 0 && Calendar.current.isDate(log.periodDate, inSameDayAs: original) {
                            log.itemID = copy.id; log.periodDate = start.startOfDay
                        }
                    }
                    if !item.skipDates.contains(where: { Calendar.current.isDate($0, inSameDayAs: original) }) { item.skipDates.append(original.startOfDay) }
                    context.insert(copy)
                } else {
                    let oldDay = item.planAnchorDate ?? item.eventStart
                    item.title = action.title; item.location = action.location; item.eventStart = start; item.eventEnd = end
                    if item.isPlan {
                        item.planAnchorDate = start.startOfDay
                        item.startMinute = Calendar.current.component(.hour, from: start) * 60 + Calendar.current.component(.minute, from: start)
                        item.endMinute = Calendar.current.component(.hour, from: end) * 60 + Calendar.current.component(.minute, from: end)
                        for log in planCompletions where log.itemID == item.id && log.scopeRaw == 0 && Calendar.current.isDate(log.periodDate, inSameDayAs: oldDay) { log.periodDate = start.startOfDay }
                    }
                }
            } else if let medID = action.medicationID, let scheduled = action.start {
                context.insert(MedicationLog(medicationID: medID, medicationName: action.title, scheduledAt: scheduled, taken: op.type == "take_medication", actedAt: now))
            } else if op.type == "add_course", let weekday = action.courseWeekday {
                let item = ScheduleItem()
                item.title = action.title; item.isRecurring = true; item.weekday = weekday
                item.startMinute = action.courseStartMinute ?? 480
                item.endMinute = action.courseEndMinute ?? (item.startMinute + 60)
                item.location = action.location; item.kind = .course; item.source = .manual
                if action.courseWeekRangeEnabled {
                    item.weekRangeEnabled = true; item.weekStart = action.courseWeekStart; item.weekEnd = action.courseWeekEnd
                }
                context.insert(item)
            } else if op.type == "add_plan", let plan = action.planDraft {
                context.insert(plan)
            } else if op.type == "complete_plan" || op.type == "uncomplete_plan", let completion = action.planCompletionDraft {
                let planID = completion.itemID
                let scope = completion.scopeRaw
                let period = completion.periodDate
                let existing = planCompletions.filter {
                    $0.itemID == planID && $0.scopeRaw == scope && Calendar.current.isDate($0.periodDate, inSameDayAs: period)
                }
                if op.type == "complete_plan" {
                    if existing.isEmpty { context.insert(completion) }
                } else {
                    for record in existing { context.delete(record) }
                }
            } else if op.type == "add_meal", let meal = action.mealDraft {
                context.insert(meal)
            } else if op.type == "add_medication", let med = action.medicationDraft {
                context.insert(med)
                needsNotificationSync = true
            } else if op.type == "delete_medication", let medID = action.medicationID {
                if let med = medications.first(where: { $0.id == medID }) { context.delete(med) }
                deletedMedicationID = medID
                needsNotificationSync = true
            } else if op.type == "delete_schedule", let schedID = action.scheduleDeleteID {
                if let item = schedules.first(where: { $0.id == schedID }) {
                    if action.scheduleDeleteOccurrence, let skipDay = action.originalDate {
                        if !item.skipDates.contains(where: { Calendar.current.isDate($0, inSameDayAs: skipDay) }) {
                            item.skipDates.append(skipDay.startOfDay)   // 仅删指定一次,整组保留
                        }
                    } else {
                        context.delete(item)
                    }
                }
            } else if op.type == "delete_meal", let mealID = action.mealDeleteID {
                if let meal = meals.first(where: { $0.id == mealID }) {
                    if let f = meal.imageFileName { pendingFileDeletions.append(f) }
                    if let f = meal.afterImageFileName { pendingFileDeletions.append(f) }
                    context.delete(meal)
                }
            } else if op.type == "update_medication", let medID = action.medicationID, let med = medications.first(where: { $0.id == medID }), let draft = action.medicationDraft {
                med.name = draft.name; med.dosage = draft.dosage
                med.timesMinutes = draft.timesMinutes; med.cycleRaw = draft.cycleRaw
                med.weekdays = draft.weekdays; med.intervalDays = draft.intervalDays; med.note = draft.note
                needsNotificationSync = true
            } else if op.type == "update_meal", let mealID = action.mealUpdateID, let meal = meals.first(where: { $0.id == mealID }), let draft = action.mealDraft {
                meal.date = draft.date; meal.mealType = draft.mealType; meal.items = draft.items
            } else if op.type == "update_plan", let planID = action.planUpdateID, let plan = schedules.first(where: { $0.id == planID }), let draft = action.planDraft {
                plan.title = draft.title; plan.note = draft.note
                plan.planScopeRaw = draft.planScopeRaw; plan.planRepeatRaw = draft.planRepeatRaw; plan.planWeekdays = draft.planWeekdays
                if draft.planHasTime {
                    plan.planHasTime = true
                    plan.startMinute = draft.startMinute; plan.endMinute = draft.endMinute
                    plan.eventStart = draft.eventStart; plan.eventEnd = draft.eventEnd
                }
            } else if op.type == "set_nutrition_targets", let targets = action.nutritionTargets {
                pendingNutritionTargets = targets   // 设置类不触碰 DB，落盘延后到提交成功后
            } else if op.type == "set_goal", let goalRaw = action.goalRaw {
                pendingGoalRaw = goalRaw
            } else if op.type == "set_semester_start", let monday = action.semesterStartDraft {
                pendingSemesterStart = monday
            } else if op.type == "set_bmr_source", let bmr = action.bmrDraft {
                pendingBMR = bmr
            } else { throw AssistantActionError.invalid("操作参数无效，未执行。") }

            if let commit { try commit() } else { try context.save() }
        } catch {
            context.rollback()
            throw error
        }

        // ===== 阶段 2：DB 已提交，处理副作用（本阶段不抛错：已提交的操作绝不因副作用问题被误报失败） =====
        // 通知同步：重新取最新用药列表；取失败时退回阶段 0 快照（剔除本次已删除项），尽力而为。
        if needsNotificationSync {
            let current = (try? context.fetch(FetchDescriptor<Medication>())) ?? medications.filter { $0.id != deletedMedicationID }
            NotificationService.shared.syncMedicationReminders(meds: current)
        }
        for filePath in pendingFileDeletions { ImageStore.delete(filePath) }

        // 设置类写入：DB 提交成功后才落盘；此前任何失败路径（校验失败/回滚）都不会留下半套设置。
        if let targets = pendingNutritionTargets {
            UserDefaults.standard.set(true, forKey: PrefKeys.customMacrosEnabled)
            UserDefaults.standard.set(targets.protein, forKey: PrefKeys.proteinTarget)
            UserDefaults.standard.set(targets.carbs, forKey: PrefKeys.carbsTarget)
            UserDefaults.standard.set(targets.fat, forKey: PrefKeys.fatTarget)
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: PrefKeys.nutritionRevision)
        }
        if let goalRaw = pendingGoalRaw {
            UserDefaults.standard.set(goalRaw, forKey: PrefKeys.goal)
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: PrefKeys.nutritionRevision)
        }
        if let monday = pendingSemesterStart {
            ScheduleItem.setSemesterStart(monday)
        }
        if let bmr = pendingBMR {
            UserDefaults.standard.set(bmr.source, forKey: PrefKeys.bmrSource)
            if let value = bmr.value {
                UserDefaults.standard.set(value, forKey: PrefKeys.measuredBMR)
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: PrefKeys.measuredBMRDate)
            }
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: PrefKeys.nutritionRevision)
        }

        return "执行成功：\n" + action.summary
    }
}
