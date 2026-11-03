#if DEBUG && targetEnvironment(simulator)
import Foundation
import SwiftData

enum AssistantEnergyProbe {
    @MainActor static func run() -> [String] {
        var lines: [String] = []
        func check(_ ok: Bool, _ label: String) { lines.append("\(ok ? "PASS" : "FAIL") \(label)") }
        do {
            let schema = Schema([ScheduleItem.self, Medication.self, MedicationLog.self, PlanCompletion.self, EnergySettingsRecord.self])
            let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
            let context = ModelContext(container)
            let now = Date(), day = now.startOfDay
            let course = ScheduleItem(); course.title = "探针课程"; course.isRecurring = true; course.weekday = day.mondayBasedWeekday
            course.startMinute = 900; course.endMinute = 960; course.location = "原教室"; course.note = "保留备注"
            let med = Medication(); med.name = "维生素C"; med.timesMinutes = [480]
            context.insert(course); context.insert(med); try context.save()
            let request = "把探针课程今天这次改到17点"
            let wrong = AssistantOperation(type: "take_medication", title: "维生素C", time: "08:00")
            do {
                _ = try AssistantActionPolicy.prepare(wrong, userText: request, schedules: [course], medications: [med], logs: [])
                check(false, "跨领域服药操作被拒绝")
            } catch { check(true, "跨领域服药操作被拒绝") }
            check(try context.fetchCount(FetchDescriptor<MedicationLog>()) == 0, "错误模型输出没有写服药记录")
            var op = AssistantOperation(type: "update_schedule", start: "17:00")
            op.targetID = course.id.uuidString; op.originalDate = AppFormat.isoDate.string(from: day)
            let action = try AssistantActionPolicy.prepare(op, userText: request, schedules: [course], medications: [med], logs: [])
            check(course.instance(on: day)?.start.asTimeString == "15:00", "仅生成预览不改日程")
            let receipt = try AssistantActionStore.apply(action, userText: request, hasImage: false, context: context)
            let all = try context.fetch(FetchDescriptor<ScheduleItem>())
            check(all.count == 2 && course.instance(on: day) == nil, "重复课程仅跳过原来这次并生成调课")
            check(course.instance(on: day.addingDays(7))?.start.asTimeString == "15:00", "下周课程时间保留")
            let moved = all.first { !$0.isRecurring }!
            check(moved.eventStart.asTimeString == "17:00" && moved.eventEnd.asTimeString == "18:00" && moved.location == "原教室" && moved.note == "保留备注", "调课时间与未修改字段正确保存")
            check(receipt.hasPrefix("执行成功"), "成功回执来自真实保存")
            var second = AssistantOperation(type: "update_schedule", start: "19:00"); second.targetID = moved.id.uuidString
            let editRequest = "把探针课程改到19点"
            let stale = try AssistantActionPolicy.prepare(second, userText: editRequest, schedules: all, medications: [med], logs: [])
            moved.title = "别人已修改"; try context.save()
            do { _ = try AssistantActionStore.apply(stale, userText: editRequest, hasImage: false, context: context); check(false, "过期预览不覆盖新改动") }
            catch { check(moved.title == "别人已修改" && moved.eventStart.asTimeString == "17:00", "过期预览不覆盖新改动") }
            let medRequest = "维生素C已服用"
            let validMed = try AssistantActionPolicy.prepare(wrong, userText: medRequest, schedules: all, medications: [med], logs: [])
            _ = try AssistantActionStore.apply(validMed, userText: medRequest, hasImage: false, context: context)
            let logs = try context.fetch(FetchDescriptor<MedicationLog>())
            check(logs.count == 1 && logs[0].taken && logs[0].scheduledAt.asTimeString == "08:00", "明确确认后才保存对应服药时点")
            do { _ = try AssistantActionStore.apply(validMed, userText: medRequest, hasImage: false, context: context); check(false, "重复确认不重复写入") }
            catch { check(try context.fetchCount(FetchDescriptor<MedicationLog>()) == 1, "重复确认不重复写入") }
            let reference = EnergySettingsRecord(); reference.effectiveAt = day.addingDays(-2); reference.bmrSource = 2; reference.measuredBMR = 1500; reference.formulaBMR = 1600
            context.insert(reference); try context.save()
            let restored = try context.fetch(FetchDescriptor<EnergySettingsRecord>())
            check(restored.count == 1 && restored[0].reference.measuredBMR == 1500, "历史参考值在 SwiftData 保存并读回")
        } catch { lines.append("FAIL 助手/历史能量探针异常 | \(error.localizedDescription)") }
        return lines
    }
}
#endif
