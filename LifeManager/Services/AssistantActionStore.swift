import Foundation
import SwiftData

@MainActor
enum AssistantActionStore {
    static func apply(_ proposed: PreparedAssistantAction, userText: String, hasImage: Bool, context: ModelContext, now: Date = Date()) throws -> String {
        let schedules = try context.fetch(FetchDescriptor<ScheduleItem>())
        let medications = try context.fetch(FetchDescriptor<Medication>())
        let logs = try context.fetch(FetchDescriptor<MedicationLog>())
        let action = try AssistantActionPolicy.prepare(proposed.operation, userText: userText, schedules: schedules, medications: medications, logs: logs, now: now, hasImage: hasImage)
        guard action.signature == proposed.signature && action.summary == proposed.summary else { throw AssistantActionError.invalid("记录已变化，原方案未执行，请重新发送指令并核对。") }
        let op = action.operation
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
                        for log in try context.fetch(FetchDescriptor<PlanCompletion>()) where log.itemID == item.id && log.scopeRaw == 0 && Calendar.current.isDate(log.periodDate, inSameDayAs: original) {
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
                        for log in try context.fetch(FetchDescriptor<PlanCompletion>()) where log.itemID == item.id && log.scopeRaw == 0 && Calendar.current.isDate(log.periodDate, inSameDayAs: oldDay) { log.periodDate = start.startOfDay }
                    }
                }
            } else if let medID = action.medicationID, let scheduled = action.start {
                context.insert(MedicationLog(medicationID: medID, medicationName: action.title, scheduledAt: scheduled, taken: op.type == "take_medication", actedAt: now))
            } else { throw AssistantActionError.invalid("操作参数无效，未执行。") }
            try context.save()
            return "执行成功：\n" + action.summary
        } catch { context.rollback(); throw error }
    }
}
