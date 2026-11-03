import UIKit
import Foundation
import SwiftData
import HealthKit
import EventKit

// MARK: - 自动化自检探针

/// 仅当启动参数包含 "-selftest" 且为 DEBUG 构建时执行(自动化测试入口,Release 正式包不可触发)。
/// 在隔离的模拟器/环境中按顺序验证各模块的真实代码路径,
/// 结果逐行写入 Documents/selftest-report.txt,以 "SELFTEST DONE" 结尾。
/// 约束:不向用户真实数据写入;健康写入仅在隔离模拟器且需 -selftest-hk-seed;
/// 日历写测试仅在模拟器内做且写后立即删除;AI 走 mock 端点不触达真实服务。
enum SelfTest {
    static var isEnabled: Bool {
        #if DEBUG
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-assistant-energy-selftest") { return true }
        #endif
        return ProcessInfo.processInfo.arguments.contains("-selftest") || ProcessInfo.processInfo.arguments.contains("-workout-selftest") || ProcessInfo.processInfo.arguments.contains("-ai-selftest") || ProcessInfo.processInfo.arguments.contains("-meal-selftest")
        #else
        false
        #endif
    }

    static func runIfNeeded() {
        guard isEnabled else { return }
        Task.detached(priority: .background) {
            await run()
        }
    }

    // MARK: 报告输出

    private static var reportURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("selftest-report.txt")
    }

    private static func append(_ line: String) {
        let data = (line + "\n").data(using: .utf8)!
        if let handle = try? FileHandle(forWritingTo: reportURL) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: reportURL)
        }
    }

    private static func record(_ ok: Bool, _ name: String, _ detail: String = "") {
        append("\(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " | \(detail)")")
    }

    // MARK: 主流程

    static func run() async {
        try? FileManager.default.removeItem(at: reportURL)
        append("SELFTEST START MyDays")
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-assistant-energy-selftest") {
            for line in await AssistantEnergyProbe.run() { append(line) }
            append("SELFTEST DONE"); return
        }
        if ProcessInfo.processInfo.arguments.contains("-meal-selftest") {
            for line in await MealFeatureProbe.run() { append(line) }
            append("SELFTEST DONE")
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-ai-selftest") {
            await aiProbe()
            append("SELFTEST DONE")
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-workout-selftest") {
            await workoutProbe()
            append("SELFTEST DONE")
            return
        }
        #endif

        // 可选:向隔离模拟器的健康库写入种子数据(需 -selftest-hk-seed;真机禁用)
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-selftest-hk-seed") {
            await hkSeedProbe()
        }
        #endif

        await healthProbe()
        persistenceProbe()
        reminderSpecProbe()
        await calendarProbe()
        await aiProbe()
        jsonProbe()

        append("SELFTEST DONE")
    }

    /// HealthKit 查询在未授权时返回 authorizationNotDetermined 属预期行为(不崩溃即通过)
    private static func hkExpected(_ error: Error) -> Bool {
        if (error as? HKError)?.code == .errorAuthorizationNotDetermined { return true }
        return error.localizedDescription.contains("Authorization not determined")
    }

    // MARK: HealthKit(只读;模拟器健康库为空库)

    private static func healthProbe() async {
        guard HKHealthStore.isHealthDataAvailable() else {
            record(false, "HealthKit 可用性", "当前环境不支持")
            return
        }
        let forbidden: [HKObjectType] = [HKObjectType.categoryType(forIdentifier: .sleepAnalysis)!,
            HKObjectType.quantityType(forIdentifier: .heartRate)!, HKObjectType.quantityType(forIdentifier: .bodyMass)!,
            HKObjectType.quantityType(forIdentifier: .oxygenSaturation)!]
        record(forbidden.allSatisfy { !HealthKitService.readTypes.contains($0) } && HealthKitService.shareTypes.isEmpty,
               "HK 仅运动及能量权限，无身体指标或写入")
        let hk = HealthKitService.shared
        let now = Date()

        // 关键回归(显式断言):活动摘要谓词的 DateComponents 必须携带 calendar,
        // 否则 HKQuery 在谓词构造阶段就抛 NSException "Date components require a calendar"。
        // 该断言直接验证构造函数输出,与下方真实调用互为印证。
        let comps = HealthKitService.activitySummaryComponents(from: now.addingDays(-7), to: now)
        record(comps.start.calendar != nil && comps.end.calendar != nil,
               "HK 谓词构造携带 calendar(显式断言)")
        do {
            let days = try await hk.activitySummaries(from: now.addingDays(-7), to: now)
            record(true, "HK activitySummaries(calendar 回归)", "\(days.count) 条")
        } catch {
            record(hkExpected(error), "HK activitySummaries(calendar 回归)", error.localizedDescription)
        }
        do {
            let v = try await hk.dailySum(type: .stepCount, unit: .count(), from: now, to: now)
            record(true, "HK dailySum(步数)", "\(v.count) 天")
        } catch {
            record(hkExpected(error), "HK dailySum(步数)", error.localizedDescription)
        }
        do {
            let w = try await hk.workouts(from: now.addingDays(-30), to: now)
            record(true, "HK workouts", "\(w.count) 条")
        } catch {
            record(hkExpected(error), "HK workouts", error.localizedDescription)
        }

    }

    // MARK: HealthKit 种子写入(仅隔离模拟器;用于验证真实数据流)

    #if DEBUG && targetEnvironment(simulator)
    private static func hkSeedProbe() async {
        let store = HKHealthStore()
        guard HKHealthStore.isHealthDataAvailable() else {
            record(false, "HK 种子写入", "环境不支持")
            return
        }
        // 请求更广的写入权限(模拟器隔离环境;真机永不执行此路径)。
        // 注意:appleExerciseTime / basalEnergyBurned 为 Apple 专有类型,App 写入会抛
        // NSException,绝不可加入 share 集合。
        var share: Set<HKSampleType> = []
        for id: HKQuantityTypeIdentifier in [.activeEnergyBurned, .stepCount] {
            if let t = HKQuantityType.quantityType(forIdentifier: id) { share.insert(t) }
        }
        do {
            try await store.requestAuthorization(toShare: share, read: HealthKitService.readTypes)
        } catch {
            record(false, "HK 种子授权", error.localizedDescription)
            return
        }
        // 等待授权状态真正落地(授权界面由 UI 测试点击,存在异步延迟)
        if let probeType = HKQuantityType.quantityType(forIdentifier: .stepCount) {
            for _ in 0..<12 {
                let status = store.authorizationStatus(for: probeType)
                if status == .sharingAuthorized { break }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        let cal = Calendar.current
        let now = Date()
        let dayStart = cal.startOfDay(for: now)

        func quantity(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit, _ value: Double) -> HKQuantitySample? {
            guard let type = HKQuantityType.quantityType(forIdentifier: id) else { return nil }
            return HKQuantitySample(type: type, quantity: HKQuantity(unit: unit, doubleValue: value), start: dayStart, end: now)
        }
        var samples: [HKObject] = []
        if let s = quantity(.activeEnergyBurned, .kilocalorie(), 386) { samples.append(s) }
        if let s = quantity(.stepCount, .count(), 6842) { samples.append(s) }
        let baselineSteps = (try? await HealthKitService.shared.dailySum(type: .stepCount, unit: .count(), from: now, to: now))?.last?.value ?? 0
        let baselineActive = (try? await HealthKitService.shared.dailySum(type: .activeEnergyBurned, unit: .kilocalorie(), from: now, to: now))?.last?.value ?? 0
        do {
            try await store.save(samples)
            record(true, "HK 种子数据写入", "\(samples.count) 条(隔离模拟器)")
        } catch {
            record(false, "HK 种子数据写入", error.localizedDescription)
        }
        // 写后读回验证真实数据流
        do {
            let steps = try await HealthKitService.shared.dailySum(type: .stepCount, unit: .count(), from: now, to: now)
            let active = try await HealthKitService.shared.dailySum(type: .activeEnergyBurned, unit: .kilocalorie(), from: now, to: now)
            let rings = try await HealthKitService.shared.activitySummaries(from: now.addingDays(-1), to: now.addingDays(1))
            record(abs((steps.last?.value ?? 0) - baselineSteps - 6842) < 0.1, "HK 读回:步数增量")
            record(abs((active.last?.value ?? 0) - baselineActive - 386) < 0.1, "HK 读回:活动能量增量")
            record(true, "HK 读回:活动摘要（模拟器可为空）", "\(rings.count) 天")
        } catch {
            record(false, "HK 写后读回", error.localizedDescription)
        }
    }
    #endif

    #if DEBUG && targetEnvironment(simulator)
    /// 仅向模拟器写一条锻炼，验证真实 HealthKit 保存、列表和详情查询。
    private static func workoutProbe() async {
        let store = HKHealthStore()
        let energy = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned)!
        let distance = HKQuantityType.quantityType(forIdentifier: .distanceWalkingRunning)!
        do {
            try await store.requestAuthorization(toShare: [HKObjectType.workoutType(), energy, distance], read: HealthKitService.readTypes)
            guard store.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized else {
                record(false, "锻炼种子授权", "未允许写入")
                return
            }
            let config = HKWorkoutConfiguration()
            config.activityType = .running
            config.locationType = .outdoor
            let start = Date().addingTimeInterval(-3 * 3600)
            let end = start.addingTimeInterval(30 * 60)
            let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: nil)
            try await builder.beginCollection(at: start)
            let samples: [HKSample] = [
                HKQuantitySample(type: energy, quantity: HKQuantity(unit: .kilocalorie(), doubleValue: 290), start: start, end: end),
                HKQuantitySample(type: distance, quantity: HKQuantity(unit: .meter(), doubleValue: 5000), start: start, end: end),
            ]
            try await builder.addSamples(samples)
            try await builder.endCollection(at: end)
            guard let workout = try await builder.finishWorkout() else {
                record(false, "锻炼种子保存", "没有返回 workout")
                return
            }
            let list = try await HealthKitService.shared.workouts(from: start.addingTimeInterval(-1), to: Date())
            guard let item = list.first(where: { $0.id == workout.uuid }) else {
                record(false, "锻炼读回", "列表缺少新记录")
                return
            }
            record(abs((item.distanceKm ?? 0) - 5) < 0.01 && abs(item.durationMinutes - 30) < 0.01, "锻炼距离与时长读回")
            record(item.paceText == "6′00″ / 公里", "锻炼配速计算")
            let totals = WorkoutTotals(workouts: [item, item])
            record(totals.count == 2 && totals.days == 1 && abs(totals.minutes - 60) < 0.01, "锻炼次数天数与分钟汇总")
            await MainActor.run { NotificationCenter.default.post(name: .workoutsShouldRefresh, object: nil) }
        } catch { record(false, "HealthKit 锻炼全链路", error.localizedDescription) }
    }
    #endif

    // MARK: SwiftData(内存库,不碰用户真实数据)

    private static func persistenceProbe() {
        do {
            let schema = Schema([ScheduleItem.self, MealRecord.self, Medication.self, MedicationLog.self, MailAccount.self])
            let config = ModelConfiguration(isStoredInMemoryOnly: true)
            let container = try ModelContainer(for: schema, configurations: [config])
            let ctx = ModelContext(container)

            let meal = MealRecord()
            meal.items = [FoodItem(name: "米饭", kcal: 200, protein: 5, carbs: 50, fat: 1)]
            meal.mealType = .lunch
            meal.note = "自检"
            ctx.insert(meal)

            let course = ScheduleItem()
            course.title = "高等数学"
            course.isRecurring = true
            course.weekday = Date().mondayBasedWeekday
            course.startMinute = 480
            course.endMinute = 580
            ctx.insert(course)

            let med = Medication()
            med.name = "维生素D"
            med.timesMinutes = [480, 1200]
            ctx.insert(med)

            try ctx.save()

            let meals = try ctx.fetch(FetchDescriptor<MealRecord>())
            record(meals.count == 1 && meals[0].items.first?.kcal == 200 && meals[0].mealType == .lunch,
                   "SwiftData 读写(餐食+明细JSON)")
            record(course.instance(on: Date()) != nil, "课程周重复实例计算")

            meals[0].note = "已更新"
            try ctx.save()
            ctx.delete(meal)
            ctx.delete(course)
            ctx.delete(med)
            try ctx.save()
            let after = try ctx.fetch(FetchDescriptor<MealRecord>())
            record(after.isEmpty, "SwiftData 更新与删除")
        } catch {
            record(false, "SwiftData 持久化", "\(error)")
        }
    }

    // MARK: 通知规格

    private static func reminderSpecProbe() {
        let med = Medication()
        med.name = "维生素D"
        med.dosage = "1粒"
        med.timesMinutes = [480, 1200]
        let specs = MedicationSpecs.specs(for: med)
        record(specs.count == 2 && specs[0].hour == 8 && specs[1].minute == 0 && specs[0].identifier.hasPrefix("med-"),
               "通知规格构建")
        med.isActive = false
        record(MedicationSpecs.specs(for: med).isEmpty, "停用药物不生成提醒")
    }

    // MARK: 日历(模拟器内写入→读取→删除;真机只做只读)

    private static func calendarProbe() async {
        let service = CalendarService.shared
        let granted = await service.requestAccess()
        guard granted else {
            append("SKIP 日历读写 | 未授权(真机需用户授权)")
            return
        }
        #if targetEnvironment(simulator)
        do {
            let store = EKEventStore()
            guard let targetCalendar = store.defaultCalendarForNewEvents else {
                record(false, "日历写入(模拟器)", "无默认日历")
                return
            }
            let event = EKEvent(eventStore: store)
            event.title = "自检事件(即将删除)"
            event.startDate = Date().addingMinutes(60)
            event.endDate = Date().addingMinutes(90)
            event.calendar = targetCalendar
            try store.save(event, span: .thisEvent)
            let events = service.events(from: Date().addingDays(-1), to: Date().addingDays(2))
            record(events.contains { $0.eventIdentifier == event.eventIdentifier }, "日历写入与读取")
            try store.remove(event, span: .thisEvent)
            record(true, "日历自检数据已清理")
        } catch {
            record(false, "日历读写", error.localizedDescription)
        }
        #else
        let events = service.events(from: Date().addingDays(-1), to: Date().addingDays(1))
        record(true, "日历只读", "\(events.count) 个事件")
        #endif
    }

    // MARK: AI 全链路(仅 mock 端点)

    private static func aiProbe() async {
        #if DEBUG && targetEnvironment(simulator)
        let endpoint = AIService.endpoint
        guard ["127.0.0.1", "localhost"].contains(endpoint.host ?? "") else {
            append("SKIP AI 全链路 | 仅允许模拟器的本地 mock 端点")
            return
        }
        let ud = UserDefaults.standard
        let savedProvider = ud.object(forKey: "ai.provider")
        let savedKeys = Dictionary(uniqueKeysWithValues: AIProvider.allCases.map { ($0, Keychain.loadAIKey(for: $0)) })
        let modelKeys = AIProvider.allCases.flatMap { [$0.textModelKey, $0.visionModelKey] }
        let savedModels = Dictionary(uniqueKeysWithValues: modelKeys.compactMap { key in ud.object(forKey: key).map { (key, $0) } })
        defer {
            if let savedProvider { ud.set(savedProvider, forKey: "ai.provider") } else { ud.removeObject(forKey: "ai.provider") }
            for key in modelKeys {
                if let old = savedModels[key] { ud.set(old, forKey: key) } else { ud.removeObject(forKey: key) }
            }
            for (provider, key) in savedKeys { try? Keychain.saveAIKey(key, for: provider) }
        }
        let image = await MainActor.run {
            UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).jpegData(withCompressionQuality: 0.8) { context in
                UIColor.white.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
            }
        }
        for provider in AIProvider.allCases {
            ud.set(provider.rawValue, forKey: "ai.provider")
            ud.set(provider.defaultTextModel, forKey: provider.textModelKey)
            ud.set(provider.defaultVisionModel, forKey: provider.visionModelKey)
            do {
                try Keychain.saveAIKey("selftest-" + provider.rawValue, for: provider)
                _ = try await AIService.shared.testConnection()
                record(true, "\(provider.name) 文本连接(mock)")
                let est = try await AIService.shared.estimateMeal(imageJPEG: image, text: "一碗米饭")
                record(!est.items.isEmpty, "\(provider.name) 图片饮食(mock)")
                let textMeal = try await AIService.shared.estimateMeal(imageJPEG: nil, text: "一碗米饭")
                record(!textMeal.items.isEmpty, "\(provider.name) 文字饮食(mock)")
                let items = try await AIService.shared.parseSchedule(text: "周三社团会议", imageJPEG: image)
                record(!items.isEmpty, "\(provider.name) 图片日程(mock)")
                let textItems = try await AIService.shared.parseSchedule(text: "周三社团会议", imageJPEG: nil)
                record(!textItems.isEmpty, "\(provider.name) 文字日程(mock)")
                let results = try await AIService.shared.classifyEmails([
                    MailClassifyInput(id: 1, from: "教务处", subject: "期末考试安排通知", snippet: "请查收"),
                ])
                record(results.first?.level == "focus", "\(provider.name) 邮件分类(mock)")
            } catch { record(false, "\(provider.name) AI 全链路(mock)", error.localizedDescription) }
        }
        ud.set(AIProvider.zhipu.rawValue, forKey: "ai.provider")
        try? Keychain.saveAIKey("selftest-unauthorized", for: .zhipu)
        do {
            _ = try await AIService.shared.testConnection()
            record(false, "AI 认证失败错误路径", "未报错")
        } catch {
            record(error.localizedDescription.contains("身份验证失败"), "AI 认证失败错误路径")
        }
        try? Keychain.saveAIKey("", for: .zhipu)
        do {
            _ = try await AIService.shared.testConnection()
            record(false, "AI 缺Key错误路径", "未报错")
        } catch {
            if case AIError.missingKey = error { record(true, "AI 缺Key错误路径") }
            else { record(false, "AI 缺Key错误路径", error.localizedDescription) }
        }
        #endif
    }

    // MARK: JSON 容错

    private static func jsonProbe() {
        do {
            let data = try AIService.shared.extractJSONObject(from: "```json\n{\"items\":[]}\n```")
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            record((obj?["items"] as? [Any])?.count == 0, "JSON 提取容错")
        } catch {
            record(false, "JSON 提取容错", "\(error)")
        }
    }
}

// MARK: - UI 自动化支撑(种子数据 + 初始 Tab)

/// 仅当 DEBUG 构建 + 启动参数 "-uitest-seed" / "-uitest-tab N" 时生效(模拟器隔离环境)。
enum UITestSupport {
    static func seedIfNeeded(context: ModelContext) {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-uitest-seed") else { return }
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-uitest-assistant-guard-fixture") {
            try? Keychain.saveAIKey("selftest-deepseek", for: .deepseek)
            let schedules = (try? context.fetch(FetchDescriptor<ScheduleItem>())) ?? []
            if !schedules.contains(where: { $0.title == "助手调课回归" }) {
                let item = ScheduleItem.makeOneOff(title: "助手调课回归", start: Date().startOfDay.addingTimeInterval(15 * 3600), durationMinutes: 60, location: "实验室")
                item.note = "assistant-guard-fixture"; context.insert(item)
            }
            for item in schedules where item.note == "assistant-guard-fixture" {
                item.eventStart = Date().startOfDay.addingTimeInterval(15 * 3600); item.eventEnd = item.eventStart.addingTimeInterval(3600)
            }
            let meds = (try? context.fetch(FetchDescriptor<Medication>())) ?? []
            if !meds.contains(where: { $0.name == "维生素C" }) { let med = Medication(); med.name = "维生素C"; med.timesMinutes = [480]; context.insert(med) }
            try? context.save()
        }
        if ProcessInfo.processInfo.arguments.contains("-uitest-energy-fixture") {
            let meals = (try? context.fetch(FetchDescriptor<MealRecord>())) ?? []
            if !meals.contains(where: { $0.note == "energy-history-fixture" }) {
                for (offset, kcal) in [(-1, 1800.0), (-2, 2400.0)] {
                    let meal = MealRecord(); meal.date = Date().startOfDay.addingDays(offset).addingTimeInterval(12 * 3600)
                    meal.note = "energy-history-fixture"; meal.items = [FoodItem(name: "历史热量回归", kcal: kcal)]; context.insert(meal)
                }
                let reference = EnergySettingsRecord(); reference.effectiveAt = Date().startOfDay.addingDays(-3)
                reference.formulaBMR = 1600; reference.activityFactor = 1.375; context.insert(reference)
                try? context.save()
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-uitest-chat-fixture") {
            try? Keychain.saveAIKey("selftest-deepseek", for: .deepseek)
        }
        if ProcessInfo.processInfo.arguments.contains("-uitest-ai-fixture") {
            UserDefaults.standard.set(AIProvider.zhipu.rawValue, forKey: "ai.provider")
            try? Keychain.saveAIKey("selftest-zhipu", for: .zhipu)
        }
        if ProcessInfo.processInfo.arguments.contains("-uitest-mail-fixture") {
            let accounts = (try? context.fetch(FetchDescriptor<MailAccount>())) ?? []
            if !accounts.contains(where: { $0.host == "mail-fixture.invalid" }) {
                let account = MailAccount()
                account.displayName = "测试邮箱"
                account.email = "test@example.invalid"
                account.host = "mail-fixture.invalid"
                context.insert(account)
                Keychain.saveMailSecret("simulator-fixture", for: account.id)
                try? context.save()
            }
        }
        #endif
        let seeded = UserDefaults.standard.bool(forKey: "uitest.seeded")
        guard !seeded else { return }

        let cal = Calendar.current
        // 课程:今天及本周若干
        let weekdays = [Date().mondayBasedWeekday, (Date().mondayBasedWeekday % 7) + 1]
        for (index, wd) in weekdays.enumerated() {
            let course = ScheduleItem()
            course.title = ["高等数学", "数据结构", "大学英语"][index % 3]
            course.kind = .course
            course.isRecurring = true
            course.weekday = wd
            course.startMinute = 480 + index * 120
            course.endMinute = 580 + index * 120
            course.location = "教1-\(101 + index)"
            context.insert(course)
        }
        // 单次活动:今晚
        let activity = ScheduleItem.makeOneOff(
            title: "社团例会",
            start: cal.date(byAdding: .hour, value: 3, to: Date()) ?? Date(),
            durationMinutes: 90,
            location: "活动中心"
        )
        context.insert(activity)
        // 三餐
        let samples: [(MealType, String, Double, Double, Double, Double)] = [
            (.breakfast, "燕麦粥、水煮蛋", 412, 18, 52, 12),
            (.lunch, "米饭、宫保鸡丁、青菜", 736, 38, 82, 21),
            (.dinner, "面条、西红柿鸡蛋汤", 521, 20, 78, 14),
        ]
        for (type, names, kcal, protein, carbs, fat) in samples {
            let meal = MealRecord()
            meal.mealType = type
            meal.date = type == .dinner ? Date().addingMinutes(-120) : Date().addingMinutes(-240)
            meal.items = [FoodItem(name: names, portion: "一份", kcal: kcal, protein: protein, carbs: carbs, fat: fat)]
            context.insert(meal)
        }
        // 用药
        let med = Medication()
        med.name = "维生素D"
        med.dosage = "1粒"
        med.timesMinutes = [8 * 60, 20 * 60]
        context.insert(med)

        try? context.save()
        UserDefaults.standard.set(true, forKey: "uitest.seeded")
        #endif // DEBUG
    }
}
