#if DEBUG && targetEnvironment(simulator)
import Foundation
import SwiftData
import UIKit
import UserNotifications

/// 独立模拟器专用，临时记录及附件在检查后删除。
enum MealFeatureProbe {
    @MainActor static func run() async -> [String] {
        guard ["127.0.0.1", "localhost"].contains(AIService.endpoint.host ?? "") else { return ["SKIP 仅可在模拟器本机 mock 服务运行特性探针"] }
        var lines: [String] = []
        func check(_ ok: Bool, _ name: String) { lines.append("\(ok ? "PASS" : "FAIL") \(name)") }
        let context = Persistence.container.mainContext
        let provider = AIProvider.current
        let key = Keychain.loadAIKey(for: .zhipu)
        defer {
            UserDefaults.standard.set(provider.rawValue, forKey: "ai.provider")
            try? Keychain.saveAIKey(key, for: .zhipu)
        }
        UserDefaults.standard.set(AIProvider.zhipu.rawValue, forKey: "ai.provider")
        try? Keychain.saveAIKey("selftest-zhipu", for: .zhipu)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 100)).image { ctx in
            UIColor.orange.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 100))
        }
        var photos: [String] = []
        let meal = MealRecord(), medication = Medication()
        medication.name = "模拟器确认探针"; medication.timesMinutes = [(Calendar.current.component(.hour, from: Date()) * 60 + Calendar.current.component(.minute, from: Date()) + 120) % 1440]
        context.insert(meal); context.insert(medication)
        defer {
            let medID = medication.id
            let logs = (try? context.fetch(FetchDescriptor<MedicationLog>(predicate: #Predicate { $0.medicationID == medID }))) ?? []
            for log in logs { context.delete(log) }
            context.delete(meal); context.delete(medication); try? context.save()
            for photo in photos { ImageStore.delete(photo) }
            NotificationService.shared.confirmation = nil
            NotificationService.shared.syncMedicationReminders(meds: (try? context.fetch(FetchDescriptor<Medication>())) ?? [])
        }
        do {
            let before = try await ImageStore.saveAsync(image), after = try await ImageStore.saveAsync(image)
            photos = [before, after]
            meal.imageFileName = before; meal.afterImageFileName = after
            meal.diningPlace = "探针食堂"; meal.latitude = 31.23; meal.longitude = 121.47; meal.priceCents = 1230
            meal.analysisAdvice = "对比测试"; meal.usedPhotoComparison = true
            try context.save()
            let mealID = meal.id
            let fetched = try context.fetch(FetchDescriptor<MealRecord>(predicate: #Predicate { $0.id == mealID })).first
            check(fetched?.priceCents == 1230 && fetched?.latitude == 31.23 && fetched?.diningPlace == "探针食堂", "SwiftData 地点、价格与坐标保存")
            check(fetched?.afterImageFileName == after && fetched?.analysisAdvice == "对比测试", "SwiftData 双照片及分析说明保存")
            let readBefore = await ImageStore.loadAsync(before), readAfter = await ImageStore.loadAsync(after)
            check(readBefore != nil && readAfter != nil, "双照片附件可异步读取")
            let jpeg = image.jpegData(compressionQuality: 0.7)!
            let estimate = try await AIService.shared.estimateMeal(imageJPEG: jpeg, text: "模拟器测试：剩余半碗", afterImageJPEG: jpeg)
            check(estimate.items.first?.kcal == 116 && estimate.items.first?.name == "米饭（双照测试）", "真实 AI 请求发送两张有序标记图片并解析净摄入（mock）")
            do {
                _ = try await AIService.shared.estimateMeal(imageJPEG: nil, text: "", afterImageJPEG: jpeg)
                check(false, "仅餐后照不能误当整餐摄入")
            } catch { check(true, "仅餐后照不能误当整餐摄入") }
            let parsed = try await AIService.shared.parseSchedule(text: "明天开会", imageJPEG: jpeg)
            let adjusted = try await AIService.shared.parseSchedule(text: "改到今天18点图书馆", imageJPEG: nil, previous: parsed)
            check(adjusted.first?.location == "图书馆" && adjusted.first?.start == "18:00", "截图草稿后接续文字调整（mock）")
            let service = NotificationService.shared
            service.registerCategories()
            let categories = await UNUserNotificationCenter.current().notificationCategories()
            check(categories.first(where: { $0.identifier == NotificationService.medCategoryID })?.actions.contains(where: { $0.title == "确认已服用" }) == true, "系统通知类别包含确认按钮")
            service.syncMedicationReminders(meds: (try? context.fetch(FetchDescriptor<Medication>())) ?? [])
            await service.waitForSync()
            let pending = await UNUserNotificationCenter.current().pendingNotificationRequests()
            check(pending.contains(where: { $0.content.userInfo["medID"] as? String == medication.id.uuidString && $0.trigger is UNCalendarNotificationTrigger }), "服药时间已排入系统定时通知队列")
            let scheduled = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-3600)
            let confirmation = NotificationService.Confirmation(medID: medication.id, name: medication.name, scheduledAt: scheduled)
            service.receiveAction(UNNotificationDefaultActionIdentifier, confirmation: confirmation)
            let medID = medication.id
            var logs = try context.fetch(FetchDescriptor<MedicationLog>(predicate: #Predicate { $0.medicationID == medID }))
            check(service.confirmation != nil && logs.isEmpty, "点通知本体只打开确认，不自动记已服")
            service.receiveAction(UNNotificationDismissActionIdentifier, confirmation: confirmation)
            logs = try context.fetch(FetchDescriptor<MedicationLog>(predicate: #Predicate { $0.medicationID == medID }))
            check(logs.isEmpty, "划掉通知不记账")
            service.receiveAction(NotificationService.actionTaken, confirmation: confirmation)
            service.receiveAction(NotificationService.actionTaken, confirmation: confirmation)
            logs = try context.fetch(FetchDescriptor<MedicationLog>(predicate: #Predicate { $0.medicationID == medID }))
            check(logs.count == 1 && logs[0].taken && logs[0].scheduledAt == scheduled, "确认只记一次，跨日仍归属原计划时间")
            let second = NotificationService.Confirmation(medID: medication.id, name: medication.name, scheduledAt: scheduled.addingTimeInterval(3600))
            service.receiveAction(NotificationService.actionSkipped, confirmation: second)
            logs = try context.fetch(FetchDescriptor<MedicationLog>(predicate: #Predicate { $0.medicationID == medID }))
            check(logs.count == 2 && logs.contains(where: { !$0.taken }), "跳过按钮独立记录")
            check(Bundle.main.object(forInfoDictionaryKey: "NSLocationWhenInUseUsageDescription") as? String != nil, "定位授权说明已包含在 App 中")
        } catch { lines.append("FAIL 特性探针异常 | \(error.localizedDescription)") }
        return lines
    }
}
#endif
