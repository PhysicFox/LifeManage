import UIKit
import Foundation
import SwiftData
import HealthKit
import EventKit
import UserNotifications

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
        if ProcessInfo.processInfo.arguments.contains("-assistant-tx-selftest") { return true }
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
        if ProcessInfo.processInfo.arguments.contains("-assistant-tx-selftest") {
            await AssistantTxProbe.run()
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
            // 仅创建 fixture 数据（若不存在）；绝不删除任何已有餐食。
            let fixtureNote = "energy-history-fixture"
            let allMeals = (try? context.fetch(FetchDescriptor<MealRecord>())) ?? []
            if !allMeals.contains(where: { $0.note == fixtureNote }) {
                for (offset, kcal) in [(-1, 1800.0), (-2, 2400.0)] {
                    let meal = MealRecord(); meal.date = Date().startOfDay.addingDays(offset).addingTimeInterval(12 * 3600)
                    meal.note = fixtureNote; meal.items = [FoodItem(name: "历史热量回归", kcal: kcal)]; context.insert(meal)
                }
                let reference = EnergySettingsRecord(); reference.effectiveAt = Date().startOfDay.addingDays(-3)
                reference.formulaBMR = 1600; reference.activityFactor = 1.25; context.insert(reference)
            }
            try? context.save()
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
        // 三餐（能量测试时跳过，避免 Date().addingMinutes(-240) 落入昨天污染能量计算）
        let isEnergyTest = ProcessInfo.processInfo.arguments.contains("-uitest-energy-fixture")
        if !isEnergyTest {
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

// MARK: - 助手执行器事务探针(-assistant-tx-selftest)

/// 验证 AssistantActionStore.apply 的事务边界:仅使用独立内存数据库与本次自建数据,
/// 通过注入保存失败(commit 抛错)验证"失败→回滚且无任何副作用",不触碰真实数据。
@MainActor
enum AssistantTxProbe {
    private static func record(_ ok: Bool, _ name: String, _ detail: String = "") {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = docs.appendingPathComponent("selftest-report.txt")
        let line = "\(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " | \(detail)")\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile(); handle.write(line.data(using: .utf8)!); try? handle.close()
        } else { try? line.data(using: .utf8)?.write(to: url) }
    }

    private struct ForcedSaveError: Error {}
    private static func failingCommit() throws { throw ForcedSaveError() }

    private static func prepared(_ op: AssistantOperation, userText: String = "", schedules: [ScheduleItem] = [], medications: [Medication] = [], logs: [MedicationLog] = [], meals: [MealRecord] = [], planCompletions: [PlanCompletion] = [], now: Date = Date()) throws -> PreparedAssistantAction {
        try AssistantActionPolicy.prepare(op, userText: userText, schedules: schedules, medications: medications, logs: logs, meals: meals, planCompletions: planCompletions, now: now, hasImage: false)
    }

    private static func medNoteCounts() async -> [String: Int] {
        let pending = await UNUserNotificationCenter.current().pendingNotificationRequests()
        var counts: [String: Int] = [:]
        for req in pending where req.identifier.hasPrefix("med-") {
            let medID = req.content.userInfo["medID"] as? String ?? "?"
            counts[medID, default: 0] += 1
        }
        return counts
    }

    private static func pollNotes(_ condition: ([String: Int]) -> Bool, seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        var counts = await medNoteCounts()
        while !condition(counts) && Date() < deadline {
            try? await Task.sleep(nanoseconds: 150_000_000)
            counts = await medNoteCounts()
        }
        return condition(counts)
    }

    static func run() async {
        do { try await body() } catch { record(false, "事务探针意外中断", String(describing: error)) }
        // 清理本次测试登记的所有用药提醒(仅 med- 前缀,不触碰其他通知)
        let pending = await UNUserNotificationCenter.current().pendingNotificationRequests()
        let medIDs = pending.map(\.identifier).filter { $0.hasPrefix("med-") }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: medIDs)
    }

    private static func body() async throws {
        let now = Date()
        let cal = Calendar.current
        // 偏好与学期设置快照,探针结束恢复(专用测试模拟器内也保持整洁)
        let prefKeys = [PrefKeys.goal, PrefKeys.nutritionRevision, PrefKeys.proteinTarget, PrefKeys.carbsTarget, PrefKeys.fatTarget, PrefKeys.customMacrosEnabled, PrefKeys.bmrSource, PrefKeys.measuredBMR, PrefKeys.measuredBMRDate]
        let prefSnapshot = Dictionary(uniqueKeysWithValues: prefKeys.map { ($0, UserDefaults.standard.object(forKey: $0)) })
        let oldSemester = ScheduleItem.semesterStart
        defer {
            for (k, v) in prefSnapshot {
                if let v { UserDefaults.standard.set(v, forKey: k) } else { UserDefaults.standard.removeObject(forKey: k) }
            }
            if let oldSemester { ScheduleItem.setSemesterStart(oldSemester) }
            let dir = ImageStore.mealsDirectory
            for name in ["tx-test-before.jpg", "tx-test-after.jpg"] { try? FileManager.default.removeItem(at: dir.appendingPathComponent(name)) }
        }

        // 隔离内存库
        let schema = Schema([ScheduleItem.self, MealRecord.self, Medication.self, MedicationLog.self, MailAccount.self, KnownMail.self, PlanCompletion.self, ChatMessageRecord.self, EnergySettingsRecord.self])
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = ModelContext(container)
        context.autosaveEnabled = false

        // 基线:清空 med- 提醒,排除历史残留;未决授权时静默获取(provisional,不弹窗)
        let center = UNUserNotificationCenter.current()
        var settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .provisional])
            settings = await center.notificationSettings()
        }
        record(settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional, "通知授权可用", "status=\(settings.authorizationStatus.rawValue)")
        let baseline = await center.pendingNotificationRequests()
        let oldMedNotes = baseline.map(\.identifier).filter { $0.hasPrefix("med-") }
        center.removePendingNotificationRequests(withIdentifiers: oldMedNotes)

        // ===== A. add_medication 成功:DB 写入 + 通知入队 =====
        var opA = AssistantOperation(type: "add_medication", title: "事务测试药甲")
        opA.dosage = "1片"; opA.times = ["08:00"]; opA.repeatRule = "daily"
        let proposedA = try prepared(opA)
        _ = try AssistantActionStore.apply(proposedA, userText: "新增用药事务测试药甲", hasImage: false, context: context, now: now)
        let medA = try context.fetch(FetchDescriptor<Medication>()).first { $0.name == "事务测试药甲" }
        record(medA != nil, "add_med 成功→DB 写入")
        let aID = medA?.id.uuidString ?? ""
        let aOK = await pollNotes({ ($0[aID] ?? 0) >= 1 }, seconds: 6)
        record(aOK, "add_med 成功→提醒入队", aOK ? "" : "medNotes=\(await medNoteCounts()) lastSyncError=\(NotificationService.shared.lastSyncError ?? "nil")")

        // ===== B. take_medication 成功 + 重复确认拦截 =====
        let minute = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        let medB = Medication()
        medB.name = "事务测试药乙"; medB.timesMinutes = [minute]
        medB.cycleRaw = MedicationCycle.daily.rawValue; medB.intervalDays = 2; medB.weekdays = []
        context.insert(medB); try context.save()
        var opB = AssistantOperation(type: "take_medication", title: "事务测试药乙")
        opB.time = String(format: "%02d:%02d", minute / 60, minute % 60)
        let medsNow = try context.fetch(FetchDescriptor<Medication>())
        let textB = "事务测试药乙吃了"
        let proposedB = try prepared(opB, userText: textB, medications: medsNow, now: now)
        _ = try AssistantActionStore.apply(proposedB, userText: textB, hasImage: false, context: context, now: now)
        let logsNow = try context.fetch(FetchDescriptor<MedicationLog>())
        record(logsNow.count == 1 && logsNow[0].taken && logsNow[0].medicationID == medB.id, "take_med 成功→写入服药记录")
        var blockedB = false
        do { _ = try prepared(opB, userText: textB, medications: medsNow, logs: logsNow, now: now) } catch { blockedB = true }
        let logsAfter = try context.fetch(FetchDescriptor<MedicationLog>())
        record(blockedB && logsAfter.count == 1, "take_med 重复确认→拦截且不重复写入")

        // ===== C. set_goal / set_nutrition_targets / set_semester_start:保存失败→偏好不落盘;成功→落盘 =====
        func pref<T>(_ key: String, as type: T.Type) -> T? { UserDefaults.standard.object(forKey: key) as? T }
        let oldGoal = pref(PrefKeys.goal, as: Int.self)
        let oldRev = pref(PrefKeys.nutritionRevision, as: Double.self)
        let oldProtein = pref(PrefKeys.proteinTarget, as: Double.self)
        let oldMacros = pref(PrefKeys.customMacrosEnabled, as: Bool.self)
        var opGoal = AssistantOperation(type: "set_goal"); opGoal.goal = "gain"
        let proposedGoal = try prepared(opGoal, now: now)
        var threw = false
        do { _ = try AssistantActionStore.apply(proposedGoal, userText: "", hasImage: false, context: context, now: now, commit: failingCommit) } catch { threw = true }
        record(threw && pref(PrefKeys.goal, as: Int.self) == oldGoal && pref(PrefKeys.nutritionRevision, as: Double.self) == oldRev, "set_goal 保存失败→偏好不落盘")
        let medCountBefore = try context.fetch(FetchDescriptor<Medication>()).count
        try context.save()
        record(try context.fetch(FetchDescriptor<Medication>()).count == medCountBefore, "保存失败回滚→无未提交残留")
        _ = try AssistantActionStore.apply(proposedGoal, userText: "", hasImage: false, context: context, now: now)
        record(UserDefaults.standard.integer(forKey: PrefKeys.goal) == NutritionGoal.gain.rawValue, "set_goal 成功→偏好落盘")

        var opT = AssistantOperation(type: "set_nutrition_targets"); opT.protein = 111; opT.carbs = 222; opT.fat = 33
        let proposedT = try prepared(opT, now: now)
        threw = false
        do { _ = try AssistantActionStore.apply(proposedT, userText: "", hasImage: false, context: context, now: now, commit: failingCommit) } catch { threw = true }
        record(threw && pref(PrefKeys.proteinTarget, as: Double.self) == oldProtein && pref(PrefKeys.customMacrosEnabled, as: Bool.self) == oldMacros, "set_nutrition 保存失败→偏好不落盘")
        _ = try AssistantActionStore.apply(proposedT, userText: "", hasImage: false, context: context, now: now)
        record(UserDefaults.standard.double(forKey: PrefKeys.proteinTarget) == 111 && UserDefaults.standard.bool(forKey: PrefKeys.customMacrosEnabled), "set_nutrition 成功→偏好落盘")

        let oldSemesterSnapshot = ScheduleItem.semesterStart
        var opS = AssistantOperation(type: "set_semester_start")
        opS.date = AppFormat.isoDate.string(from: PlannerEngine.weekStart(now).addingDays(14))
        let proposedS = try prepared(opS, now: now)
        threw = false
        do { _ = try AssistantActionStore.apply(proposedS, userText: "", hasImage: false, context: context, now: now, commit: failingCommit) } catch { threw = true }
        record(threw && ScheduleItem.semesterStart == oldSemesterSnapshot, "set_semester 保存失败→学期设置不变")
        _ = try AssistantActionStore.apply(proposedS, userText: "", hasImage: false, context: context, now: now)
        record(ScheduleItem.semesterStart == PlannerEngine.weekStart(now).addingDays(14), "set_semester 成功→学期设置更新")

        // ===== D. delete_meal:保存失败→两张附件保留+DB 回滚;成功→附件与记录一并删除 =====
        let dir = ImageStore.mealsDirectory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let beforeURL = dir.appendingPathComponent("tx-test-before.jpg")
        let afterURL = dir.appendingPathComponent("tx-test-after.jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: beforeURL)
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: afterURL)
        let meal = MealRecord()
        meal.date = now; meal.mealType = .lunch
        meal.items = [FoodItem(name: "事务测试餐", kcal: 500, protein: 10, carbs: 50, fat: 10)]
        meal.imageFileName = "tx-test-before.jpg"; meal.afterImageFileName = "tx-test-after.jpg"
        context.insert(meal); try context.save()
        var opD = AssistantOperation(type: "delete_meal"); opD.mealType = "lunch"
        let textD = "删除今天的午餐记录"
        let mealsNow = try context.fetch(FetchDescriptor<MealRecord>())
        let proposedD = try prepared(opD, userText: textD, meals: mealsNow, now: now)
        var threwD = false
        do { _ = try AssistantActionStore.apply(proposedD, userText: textD, hasImage: false, context: context, now: now, commit: failingCommit) } catch { threwD = true }
        let filesKept = FileManager.default.fileExists(atPath: beforeURL.path) && FileManager.default.fileExists(atPath: afterURL.path)
        try context.save()
        let mealsAfterRollback = try context.fetch(FetchDescriptor<MealRecord>())
        record(threwD && filesKept && mealsAfterRollback.count == 1, "delete_meal 保存失败→附件保留+DB 回滚")
        _ = try AssistantActionStore.apply(proposedD, userText: textD, hasImage: false, context: context, now: now)
        let filesGone = !FileManager.default.fileExists(atPath: beforeURL.path) && !FileManager.default.fileExists(atPath: afterURL.path)
        let mealsGone = try context.fetch(FetchDescriptor<MealRecord>()).isEmpty
        record(filesGone && mealsGone, "delete_meal 成功→两张附件与记录一并删除")

        // ===== E. update_schedule:保存失败→原日程不变;成功→字段更新 =====
        let startToday = cal.date(bySettingHour: 10, minute: 0, second: 0, of: now)!
        let item = ScheduleItem.makeOneOff(title: "事务测试日程", start: startToday, durationMinutes: 60, location: "旧地点")
        context.insert(item); try context.save()
        var opE = AssistantOperation(type: "update_schedule", title: "事务测试日程")
        opE.targetID = item.id.uuidString
        opE.originalDate = AppFormat.isoDate.string(from: startToday)
        opE.start = "15:00"; opE.end = "16:00"
        opE.newTitle = "事务测试日程改"; opE.newLocation = "新地点"
        let textE = "把事务测试日程改到15:00"
        let schedsE = try context.fetch(FetchDescriptor<ScheduleItem>())
        let proposedE = try prepared(opE, userText: textE, schedules: schedsE, now: now)
        var threwE = false
        do { _ = try AssistantActionStore.apply(proposedE, userText: textE, hasImage: false, context: context, now: now, commit: failingCommit) } catch { threwE = true }
        try context.save()
        let orig = try context.fetch(FetchDescriptor<ScheduleItem>()).first { $0.id == item.id }
        let unchanged = orig?.title == "事务测试日程" && orig?.location == "旧地点" && orig?.skipDates.isEmpty == true && orig?.eventStart == startToday
        record(threwE && unchanged, "update_schedule 保存失败→原日程不变且无 skipDate")
        _ = try AssistantActionStore.apply(proposedE, userText: textE, hasImage: false, context: context, now: now)
        let changed = try context.fetch(FetchDescriptor<ScheduleItem>()).first { $0.id == item.id }
        let newStart = cal.date(bySettingHour: 15, minute: 0, second: 0, of: now)
        record(changed?.title == "事务测试日程改" && changed?.location == "新地点" && changed?.eventStart == newStart, "update_schedule 成功→字段更新")

        // ===== F. complete_plan / uncomplete_plan:成功→1条;重复确认→拦截;取消→0条 =====
        let plan = ScheduleItem()
        plan.title = "事务测试计划"; plan.isPlan = true
        plan.planScopeRaw = 0; plan.planRepeatRaw = 1; plan.planAnchorDate = now.startOfDay
        context.insert(plan); try context.save()
        var opF = AssistantOperation(type: "complete_plan", title: "事务测试计划")
        let schedsF = try context.fetch(FetchDescriptor<ScheduleItem>())
        let proposedF = try prepared(opF, schedules: schedsF, now: now)
        _ = try AssistantActionStore.apply(proposedF, userText: "", hasImage: false, context: context, now: now)
        var compsF = try context.fetch(FetchDescriptor<PlanCompletion>()).filter { $0.itemID == plan.id }
        record(compsF.count == 1, "complete_plan 成功→1 条完成记录")
        var blockedF = false
        do {
            let schedsF2 = try context.fetch(FetchDescriptor<ScheduleItem>())
            let compsF2 = try context.fetch(FetchDescriptor<PlanCompletion>())
            _ = try prepared(opF, schedules: schedsF2, planCompletions: compsF2, now: now)
        } catch { blockedF = true }
        compsF = try context.fetch(FetchDescriptor<PlanCompletion>()).filter { $0.itemID == plan.id }
        record(blockedF && compsF.count == 1, "complete_plan 重复确认→拦截且不重复写入")
        var opU = AssistantOperation(type: "uncomplete_plan", title: "事务测试计划")
        let compsAll = try context.fetch(FetchDescriptor<PlanCompletion>())
        let proposedU = try prepared(opU, schedules: schedsF, planCompletions: compsAll, now: now)
        _ = try AssistantActionStore.apply(proposedU, userText: "", hasImage: false, context: context, now: now)
        var compsU = try context.fetch(FetchDescriptor<PlanCompletion>()).filter { $0.itemID == plan.id }
        record(compsU.isEmpty, "uncomplete_plan 成功→完成记录清零")
        var blockedU = false
        do {
            let schedsF3 = try context.fetch(FetchDescriptor<ScheduleItem>())
            _ = try prepared(opU, schedules: schedsF3, planCompletions: [], now: now)
        } catch { blockedU = true }
        compsU = try context.fetch(FetchDescriptor<PlanCompletion>()).filter { $0.itemID == plan.id }
        record(blockedU && compsU.isEmpty, "uncomplete_plan 重复确认→拦截")

        // ===== G. delete_medication:保存失败→提醒保留+DB 回滚;成功→提醒随 DB 同步 =====
        let medsG = try context.fetch(FetchDescriptor<Medication>())
        guard let medAG = medsG.first(where: { $0.name == "事务测试药甲" }) else {
            record(false, "delete_med 前置失败:未找到事务测试药甲")
            return
        }
        var opG = AssistantOperation(type: "delete_medication", title: "事务测试药甲")
        let textG = "删除事务测试药甲"
        let proposedG = try prepared(opG, userText: textG, medications: medsG, now: now)
        var threwG = false
        do { _ = try AssistantActionStore.apply(proposedG, userText: textG, hasImage: false, context: context, now: now, commit: failingCommit) } catch { threwG = true }
        let gKeptDB = threwG && ((try? context.fetch(FetchDescriptor<Medication>())) ?? []).contains { $0.id == medAG.id }
        let gKeptNotes = gKeptDB ? await pollNotes({ ($0[medAG.id.uuidString] ?? 0) >= 1 }, seconds: 4) : false
        record(gKeptDB && gKeptNotes, "delete_med 保存失败→DB 回滚且提醒保留", gKeptNotes ? "" : "medNotes=\(await medNoteCounts())")
        _ = try AssistantActionStore.apply(proposedG, userText: textG, hasImage: false, context: context, now: now)
        let medAGone = !(try context.fetch(FetchDescriptor<Medication>()).contains { $0.id == medAG.id })
        let medANotesGone = medAGone ? await pollNotes({ ($0[medAG.id.uuidString] ?? 0) == 0 }, seconds: 4) : false
        record(medAGone && medANotesGone, "delete_med 成功→DB 删除且其提醒移除")

        // ===== H. 删除最后一味药→med- 提醒清零 =====
        let medsH = try context.fetch(FetchDescriptor<Medication>())
        var opH = AssistantOperation(type: "delete_medication", title: "事务测试药乙")
        let textH = "删除事务测试药乙"
        let proposedH = try prepared(opH, userText: textH, medications: medsH, now: now)
        _ = try AssistantActionStore.apply(proposedH, userText: textH, hasImage: false, context: context, now: now)
        let hDB = try context.fetch(FetchDescriptor<Medication>()).isEmpty
        let hNotes = hDB ? await pollNotes({ $0.values.allSatisfy { $0 == 0 } }, seconds: 4) : false
        record(hDB && hNotes, "删除全部用药→med- 提醒清零")

        // ===== I. delete_schedule 范围安全:意图门/名称一致/单次与整组/歧义/重复执行/失败注入 =====
        func makeCourse(_ title: String, weekday: Int) -> ScheduleItem {
            let c = ScheduleItem()
            c.title = title; c.isRecurring = true; c.weekday = weekday
            c.startMinute = 600; c.endMinute = 660; c.source = .manual
            return c
        }
        let todayStr = AppFormat.isoDate.string(from: now)
        // I1 单次日程删除成功 + 文案披露
        let single = ScheduleItem.makeOneOff(title: "事务测试单次日程", start: cal.date(bySettingHour: 19, minute: 0, second: 0, of: now)!, durationMinutes: 30, location: "")
        context.insert(single); try context.save()
        var opI1 = AssistantOperation(type: "delete_schedule", title: "事务测试单次日程")
        opI1.targetID = single.id.uuidString
        let pI1 = try prepared(opI1, userText: "删除事务测试单次日程", schedules: try context.fetch(FetchDescriptor<ScheduleItem>()), now: now)
        _ = try AssistantActionStore.apply(pI1, userText: "删除事务测试单次日程", hasImage: false, context: context, now: now)
        let i1Gone = !(try context.fetch(FetchDescriptor<ScheduleItem>())).contains { $0.id == single.id }
        record(i1Gone && pI1.summary.contains("单次日程"), "delete_schedule 单次日程→整条删除且文案披露", pI1.summary.replacingOccurrences(of: "\n", with: " "))
        // I2 单次日程保存失败注入→条目保留
        let single2 = ScheduleItem.makeOneOff(title: "事务测试单次日程乙", start: cal.date(bySettingHour: 20, minute: 0, second: 0, of: now)!, durationMinutes: 30, location: "")
        context.insert(single2); try context.save()
        var opI2 = AssistantOperation(type: "delete_schedule", title: "事务测试单次日程乙")
        opI2.targetID = single2.id.uuidString
        let pI2 = try prepared(opI2, userText: "删除事务测试单次日程乙", schedules: try context.fetch(FetchDescriptor<ScheduleItem>()), now: now)
        var threwI2 = false
        do { _ = try AssistantActionStore.apply(pI2, userText: "删除事务测试单次日程乙", hasImage: false, context: context, now: now, commit: failingCommit) } catch { threwI2 = true }
        try context.save()
        let i2Kept = (try context.fetch(FetchDescriptor<ScheduleItem>())).contains { $0.id == single2.id }
        record(threwI2 && i2Kept, "delete_schedule 保存失败→DB 回滚条目保留")
        // I3 重复课程 occurrence:仅跳过指定一次,其他周保留 + 文案披露
        let course = makeCourse("事务测试课程", weekday: now.mondayBasedWeekday)
        context.insert(course); try context.save()
        var opI3 = AssistantOperation(type: "delete_schedule", title: "事务测试课程")
        opI3.targetID = course.id.uuidString
        opI3.originalDate = todayStr
        let pI3 = try prepared(opI3, userText: "删除事务测试课程今天这一次", schedules: try context.fetch(FetchDescriptor<ScheduleItem>()), now: now)
        _ = try AssistantActionStore.apply(pI3, userText: "删除事务测试课程今天这一次", hasImage: false, context: context, now: now)
        let cNow = try context.fetch(FetchDescriptor<ScheduleItem>()).first { $0.id == course.id }
        let i3Skip = cNow?.skipDates.contains(where: { cal.isDate($0, inSameDayAs: now) }) == true
        let i3OtherWeeks = cNow?.instance(on: now.addingDays(7)) != nil
        record(cNow != nil && i3Skip && i3OtherWeeks && pI3.summary.contains("这一次") && pI3.summary.contains("其他周次保留"), "delete_schedule 重复日程 occurrence→仅跳过一次且文案披露", pI3.summary.replacingOccurrences(of: "\n", with: " "))
        // I4 重复课程 occurrence 缺 originalDate→拒绝
        let courseB = makeCourse("事务测试课程丙", weekday: now.addingDays(1).mondayBasedWeekday)
        context.insert(courseB); try context.save()
        var opI4 = AssistantOperation(type: "delete_schedule", title: "事务测试课程丙")
        opI4.targetID = courseB.id.uuidString
        var blockedI4 = false
        do { _ = try prepared(opI4, userText: "删除事务测试课程丙", schedules: try context.fetch(FetchDescriptor<ScheduleItem>()), now: now) } catch { blockedI4 = true }
        record(blockedI4, "delete_schedule 重复日程缺 originalDate→拒绝")
        // I5 scope=series 但原话无整组授权→拒绝
        var opI5 = AssistantOperation(type: "delete_schedule", title: "事务测试课程")
        opI5.targetID = course.id.uuidString; opI5.scope = "series"
        var blockedI5 = false
        do { _ = try prepared(opI5, userText: "删除事务测试课程", schedules: try context.fetch(FetchDescriptor<ScheduleItem>()), now: now) } catch { blockedI5 = true }
        record(blockedI5, "delete_schedule series 无整组授权→拒绝")
        // I6 scope=series + 明确授权→整组删除 + 文案写明范围
        var opI6 = AssistantOperation(type: "delete_schedule", title: "事务测试课程")
        opI6.targetID = course.id.uuidString; opI6.scope = "series"
        let textI6 = "把事务测试课程的整个系列都删掉"
        let pI6 = try prepared(opI6, userText: textI6, schedules: try context.fetch(FetchDescriptor<ScheduleItem>()), now: now)
        _ = try AssistantActionStore.apply(pI6, userText: textI6, hasImage: false, context: context, now: now)
        let i6Gone = !(try context.fetch(FetchDescriptor<ScheduleItem>())).contains { $0.id == course.id }
        record(i6Gone && pI6.summary.contains("整个重复系列"), "delete_schedule series 明确授权→整组删除且文案写明范围", pI6.summary.replacingOccurrences(of: "\n", with: " "))
        // I7 名称与 targetID 不一致→拒绝
        let singleD = ScheduleItem.makeOneOff(title: "事务测试日程丁", start: cal.date(bySettingHour: 21, minute: 0, second: 0, of: now)!, durationMinutes: 30, location: "")
        context.insert(singleD); try context.save()
        var opI7 = AssistantOperation(type: "delete_schedule", title: "事务测试日程丁")
        opI7.targetID = singleD.id.uuidString
        var blockedI7 = false
        do { _ = try prepared(opI7, userText: "删除事务测试日程改", schedules: try context.fetch(FetchDescriptor<ScheduleItem>()), now: now) } catch { blockedI7 = true }
        record(blockedI7, "delete_schedule 原话名称与目标不一致→拒绝")
        // I8 原话未点名→拒绝
        var blockedI8 = false
        do { _ = try prepared(opI7, userText: "删掉它", schedules: try context.fetch(FetchDescriptor<ScheduleItem>()), now: now) } catch { blockedI8 = true }
        record(blockedI8, "delete_schedule 原话未明确名称→拒绝")
        // I9 非删除意图→拒绝
        var blockedI9 = false
        do { _ = try prepared(opI7, userText: "看看事务测试日程丁的安排", schedules: try context.fetch(FetchDescriptor<ScheduleItem>()), now: now) } catch { blockedI9 = true }
        record(blockedI9, "delete_schedule 非删除原话→拒绝")
        // I10 同名歧义:两条同名重复课程,occurrence 无日期→拒绝;带日期→仅跳过目标那一天
        let dup1 = makeCourse("事务测试同名课", weekday: now.mondayBasedWeekday)
        let dup2 = makeCourse("事务测试同名课", weekday: now.addingDays(1).mondayBasedWeekday)
        context.insert(dup1); context.insert(dup2); try context.save()
        var opI10 = AssistantOperation(type: "delete_schedule", title: "事务测试同名课")
        opI10.targetID = dup1.id.uuidString
        var blockedI10a = false
        do { _ = try prepared(opI10, userText: "删除事务测试同名课", schedules: try context.fetch(FetchDescriptor<ScheduleItem>()), now: now) } catch { blockedI10a = true }
        opI10.originalDate = todayStr
        let textI10 = "删除事务测试同名课今天这一次"
        let pI10 = try prepared(opI10, userText: textI10, schedules: try context.fetch(FetchDescriptor<ScheduleItem>()), now: now)
        _ = try AssistantActionStore.apply(pI10, userText: textI10, hasImage: false, context: context, now: now)
        let dup1Now = try context.fetch(FetchDescriptor<ScheduleItem>()).first { $0.id == dup1.id }
        let i10Skip = dup1Now?.skipDates.contains(where: { cal.isDate($0, inSameDayAs: now) }) == true
        record(blockedI10a && i10Skip && dup1Now != nil, "delete_schedule 同名歧义→无日期拒绝,有日期仅跳过目标一次")
        // I11 occurrence 重复执行→拦截
        var blockedI11 = false
        do { _ = try prepared(opI3, userText: "删除事务测试课程今天这一次", schedules: try context.fetch(FetchDescriptor<ScheduleItem>()), now: now) } catch { blockedI11 = true }
        record(blockedI11, "delete_schedule occurrence 重复执行→拦截")
        // I12 series 重复执行(整组已删)→拦截
        var blockedI12 = false
        do { _ = try prepared(opI6, userText: textI6, schedules: try context.fetch(FetchDescriptor<ScheduleItem>()), now: now) } catch { blockedI12 = true }
        record(blockedI12, "delete_schedule series 重复执行→拦截")
        // I13 occurrence 保存失败注入→skipDates 无残留;成功→追加
        let courseE = makeCourse("事务测试课程戊", weekday: now.mondayBasedWeekday)
        context.insert(courseE); try context.save()
        var opI13 = AssistantOperation(type: "delete_schedule", title: "事务测试课程戊")
        opI13.targetID = courseE.id.uuidString; opI13.originalDate = todayStr
        let textI13 = "删除事务测试课程戊今天这一次"
        let pI13 = try prepared(opI13, userText: textI13, schedules: try context.fetch(FetchDescriptor<ScheduleItem>()), now: now)
        var threwI13 = false
        do { _ = try AssistantActionStore.apply(pI13, userText: textI13, hasImage: false, context: context, now: now, commit: failingCommit) } catch { threwI13 = true }
        try context.save()
        let eAfterFail = try context.fetch(FetchDescriptor<ScheduleItem>()).first { $0.id == courseE.id }
        let i13Clean = eAfterFail?.skipDates.isEmpty == true
        _ = try AssistantActionStore.apply(pI13, userText: textI13, hasImage: false, context: context, now: now)
        let eAfterOK = try context.fetch(FetchDescriptor<ScheduleItem>()).first { $0.id == courseE.id }
        let i13Skipped = eAfterOK?.skipDates.contains(where: { cal.isDate($0, inSameDayAs: now) }) == true
        record(threwI13 && i13Clean && i13Skipped, "delete_schedule occurrence 保存失败→skipDates 无残留,成功后追加")

        // ===== J. delete_schedule 二次加固:用户日期核对与同名唯一性 =====
        let nextWeekStr = AppFormat.isoDate.string(from: now.addingDays(7))
        // J1 两个同名单次日程,原话无日期→拒绝
        let dA = ScheduleItem.makeOneOff(title: "事务测试同名单次", start: cal.date(bySettingHour: 9, minute: 0, second: 0, of: now)!, durationMinutes: 30, location: "")
        let dB = ScheduleItem.makeOneOff(title: "事务测试同名单次", start: cal.date(bySettingHour: 9, minute: 0, second: 0, of: now.addingDays(1))!, durationMinutes: 30, location: "")
        context.insert(dA); context.insert(dB); try context.save()
        var opJ1 = AssistantOperation(type: "delete_schedule", title: "事务测试同名单次")
        opJ1.targetID = dA.id.uuidString
        var blockedJ1 = false
        do { _ = try prepared(opJ1, userText: "删除事务测试同名单次", schedules: try context.fetch(FetchDescriptor<ScheduleItem>()), now: now) } catch { blockedJ1 = true }
        // J2 原话说今天→仅删今天那条,明天那条保留
        var opJ2 = AssistantOperation(type: "delete_schedule", title: "事务测试同名单次")
        opJ2.targetID = dA.id.uuidString
        let textJ2 = "删除事务测试同名单次今天的这一次"
        let pJ2 = try prepared(opJ2, userText: textJ2, schedules: try context.fetch(FetchDescriptor<ScheduleItem>()), now: now)
        _ = try AssistantActionStore.apply(pJ2, userText: textJ2, hasImage: false, context: context, now: now)
        let afterJ2 = try context.fetch(FetchDescriptor<ScheduleItem>())
        record(blockedJ1 && !afterJ2.contains { $0.id == dA.id } && afterJ2.contains { $0.id == dB.id }, "delete_schedule 同名单次→无日期拒绝,说今天仅删今天那条")
        // J3 用户说今天,模型 originalDate 给下周→拒绝
        let courseJ = makeCourse("事务测试课程己", weekday: now.mondayBasedWeekday)
        context.insert(courseJ); try context.save()
        var opJ3 = AssistantOperation(type: "delete_schedule", title: "事务测试课程己")
        opJ3.targetID = courseJ.id.uuidString; opJ3.originalDate = nextWeekStr
        var blockedJ3 = false
        do { _ = try prepared(opJ3, userText: "删除事务测试课程己今天这一次", schedules: try context.fetch(FetchDescriptor<ScheduleItem>()), now: now) } catch { blockedJ3 = true }
        // J4 用户没说日期,模型给今天→拒绝(不得仅凭模型值判定用户意图)
        var opJ4 = AssistantOperation(type: "delete_schedule", title: "事务测试课程己")
        opJ4.targetID = courseJ.id.uuidString; opJ4.originalDate = todayStr
        var blockedJ4 = false
        do { _ = try prepared(opJ4, userText: "删除事务测试课程己的这一次", schedules: try context.fetch(FetchDescriptor<ScheduleItem>()), now: now) } catch { blockedJ4 = true }
        // J5 两个同名重复课程同一星期(同日双实例)→拒绝
        let s1 = makeCourse("事务测试同名重复", weekday: now.mondayBasedWeekday)
        let s2 = makeCourse("事务测试同名重复", weekday: now.mondayBasedWeekday)
        context.insert(s1); context.insert(s2); try context.save()
        var opJ5 = AssistantOperation(type: "delete_schedule", title: "事务测试同名重复")
        opJ5.targetID = s1.id.uuidString; opJ5.originalDate = todayStr
        var blockedJ5 = false
        do { _ = try prepared(opJ5, userText: "删除事务测试同名重复今天这一次", schedules: try context.fetch(FetchDescriptor<ScheduleItem>()), now: now) } catch { blockedJ5 = true }
        let schedsJ = try context.fetch(FetchDescriptor<ScheduleItem>())
        let j3Clean = schedsJ.first { $0.id == courseJ.id }?.skipDates.isEmpty == true
        let j5Clean = schedsJ.first { $0.id == s1.id }?.skipDates.isEmpty == true
        record(blockedJ3 && blockedJ4 && blockedJ5 && j3Clean && j5Clean, "delete_schedule 说今天给下周/无日期仅模型给/同日双实例→拒绝且确认前不写入")
        // J6 原话 M月d日 与 originalDate 一致→仅跳过一次
        var opJ6 = AssistantOperation(type: "delete_schedule", title: "事务测试课程己")
        opJ6.targetID = courseJ.id.uuidString; opJ6.originalDate = todayStr
        let mdText = String(format: "删除事务测试课程己%d月%d日这一次", cal.component(.month, from: now), cal.component(.day, from: now))
        let pJ6 = try prepared(opJ6, userText: mdText, schedules: try context.fetch(FetchDescriptor<ScheduleItem>()), now: now)
        _ = try AssistantActionStore.apply(pJ6, userText: mdText, hasImage: false, context: context, now: now)
        let courseJAfter = try context.fetch(FetchDescriptor<ScheduleItem>()).first { $0.id == courseJ.id }
        let j6Skip = courseJAfter?.skipDates.contains(where: { cal.isDate($0, inSameDayAs: now) }) == true
        record(j6Skip, "delete_schedule 原话 M月d日 与 originalDate 一致→仅跳过一次")

        // ===== K. delete_medication / delete_meal 删除意图与参数核对 =====
        let medK = Medication()
        medK.name = "事务测试药辛"; medK.timesMinutes = [480]
        medK.cycleRaw = MedicationCycle.daily.rawValue; medK.intervalDays = 2
        context.insert(medK); try context.save()
        // K1 否定/无删除意图 → 拒绝
        var bK1a = false, bK1b = false
        do { _ = try prepared(AssistantOperation(type: "delete_medication", title: "事务测试药辛"), userText: "不要删事务测试药辛", medications: try context.fetch(FetchDescriptor<Medication>()), now: now) } catch { bK1a = true }
        do { _ = try prepared(AssistantOperation(type: "delete_medication", title: "事务测试药辛"), userText: "事务测试药辛吃了吗", medications: try context.fetch(FetchDescriptor<Medication>()), now: now) } catch { bK1b = true }
        record(bK1a && bK1b, "delete_med 否定/无删除意图→拒绝")
        // K2 模型药名与原话不符 → 拒绝
        var bK2 = false
        do { _ = try prepared(AssistantOperation(type: "delete_medication", title: "事务测试药壬"), userText: "删掉事务测试药辛", medications: try context.fetch(FetchDescriptor<Medication>()), now: now) } catch { bK2 = true }
        record(bK2, "delete_med 原话药名与目标不符→拒绝")
        // K3 成功
        let medG2 = Medication()
        medG2.name = "事务测试药庚"; medG2.timesMinutes = [600]
        medG2.cycleRaw = MedicationCycle.daily.rawValue; medG2.intervalDays = 2
        context.insert(medG2); try context.save()
        let textK3 = "删掉事务测试药庚的用药计划"
        let pK3 = try prepared(AssistantOperation(type: "delete_medication", title: "事务测试药庚"), userText: textK3, medications: try context.fetch(FetchDescriptor<Medication>()), now: now)
        _ = try AssistantActionStore.apply(pK3, userText: textK3, hasImage: false, context: context, now: now)
        let medsAfterK3 = try context.fetch(FetchDescriptor<Medication>())
        record(!medsAfterK3.contains { $0.name == "事务测试药庚" }, "delete_med 成功→DB 删除")
        // K4 保存失败 → 保留
        let textK4 = "删除事务测试药辛"
        let pK4 = try prepared(AssistantOperation(type: "delete_medication", title: "事务测试药辛"), userText: textK4, medications: try context.fetch(FetchDescriptor<Medication>()), now: now)
        var threwK4 = false
        do { _ = try AssistantActionStore.apply(pK4, userText: textK4, hasImage: false, context: context, now: now, commit: failingCommit) } catch { threwK4 = true }
        try context.save()
        let medsAfterK4 = try context.fetch(FetchDescriptor<Medication>())
        record(threwK4 && medsAfterK4.contains { $0.name == "事务测试药辛" }, "delete_med 保存失败→DB 回滚保留")
        // K5-K7+K10 非法日期/未知餐次/餐次不符/日期不符 → 拒绝(均发生在匹配前,无回退)
        var b5 = false, b6 = false, b7 = false, b10 = false
        do { var o = AssistantOperation(type: "delete_meal"); o.mealType = "dinner"; o.date = "2026-13-99"; _ = try prepared(o, userText: "删除晚餐记录", now: now) } catch { b5 = true }
        do { var o = AssistantOperation(type: "delete_meal"); o.mealType = "brunch"; o.date = todayStr; _ = try prepared(o, userText: "删除今天的晚餐记录", now: now) } catch { b6 = true }
        do { var o = AssistantOperation(type: "delete_meal"); o.mealType = "dinner"; o.date = todayStr; _ = try prepared(o, userText: "删除今天的午饭记录", now: now) } catch { b7 = true }
        do { var o = AssistantOperation(type: "delete_meal"); o.mealType = "dinner"; o.date = todayStr; _ = try prepared(o, userText: "删除明天的晚餐记录", now: now) } catch { b10 = true }
        record(b5 && b6 && b7 && b10, "delete_meal 非法日期/未知餐次/餐次不符/日期不符→拒绝且不回退")
        // K8 成功
        let mealKD = MealRecord()
        mealKD.date = now; mealKD.mealType = .dinner
        mealKD.items = [FoodItem(name: "事务测试晚餐", kcal: 600, protein: 20, carbs: 60, fat: 20)]
        context.insert(mealKD); try context.save()
        let textK8 = "删除今天的晚餐记录"
        var opK8 = AssistantOperation(type: "delete_meal"); opK8.mealType = "dinner"; opK8.date = todayStr
        let pK8 = try prepared(opK8, userText: textK8, meals: try context.fetch(FetchDescriptor<MealRecord>()), now: now)
        _ = try AssistantActionStore.apply(pK8, userText: textK8, hasImage: false, context: context, now: now)
        let mealsAfterK8 = try context.fetch(FetchDescriptor<MealRecord>())
        record(!mealsAfterK8.contains { $0.id == mealKD.id }, "delete_meal 成功→记录删除")
        // K9 保存失败 → 保留
        let mealKL = MealRecord()
        mealKL.date = now; mealKL.mealType = .lunch
        mealKL.items = [FoodItem(name: "事务测试午餐", kcal: 500, protein: 15, carbs: 55, fat: 15)]
        context.insert(mealKL); try context.save()
        let textK9 = "删除今天的午餐记录"
        var opK9 = AssistantOperation(type: "delete_meal"); opK9.mealType = "lunch"
        let pK9 = try prepared(opK9, userText: textK9, meals: try context.fetch(FetchDescriptor<MealRecord>()), now: now)
        var threwK9 = false
        do { _ = try AssistantActionStore.apply(pK9, userText: textK9, hasImage: false, context: context, now: now, commit: failingCommit) } catch { threwK9 = true }
        try context.save()
        let mealsAfterK9 = try context.fetch(FetchDescriptor<MealRecord>())
        record(threwK9 && mealsAfterK9.contains { $0.id == mealKL.id }, "delete_meal 保存失败→记录保留")

        // ===== L. 编辑类操作(update_medication / update_meal / update_plan)端到端 =====
        // L1 update_medication 成功:DB 变更 + 提醒重排
        let medsL = try context.fetch(FetchDescriptor<Medication>())
        guard let medL = medsL.first(where: { $0.name == "事务测试药辛" }) else {
            record(false, "update_med 前置失败:未找到事务测试药辛")
            return
        }
        var opL1 = AssistantOperation(type: "update_medication")
        opL1.targetID = medL.id.uuidString; opL1.times = ["07:30"]; opL1.repeatRule = "daily"
        let pL1 = try prepared(opL1, userText: "事务测试药辛改成七点半", medications: medsL, now: now)
        _ = try AssistantActionStore.apply(pL1, userText: "事务测试药辛改成七点半", hasImage: false, context: context, now: now)
        let medLAfter = try context.fetch(FetchDescriptor<Medication>()).first { $0.id == medL.id }
        let l1DB = medLAfter?.timesMinutes == [450] && medLAfter?.cycleRaw == MedicationCycle.daily.rawValue
        let l1Notes = l1DB ? await pollNotes({ ($0[medL.id.uuidString] ?? 0) >= 1 }, seconds: 4) : false
        record(l1DB && l1Notes, "update_med 成功→DB 变更且提醒重排")
        // L2 保存失败注入→回滚
        var opL2 = AssistantOperation(type: "update_medication")
        opL2.targetID = medL.id.uuidString; opL2.times = ["08:15"]
        let pL2 = try prepared(opL2, userText: "事务测试药辛改成八点一刻", medications: try context.fetch(FetchDescriptor<Medication>()), now: now)
        var threwL2 = false
        do { _ = try AssistantActionStore.apply(pL2, userText: "事务测试药辛改成八点一刻", hasImage: false, context: context, now: now, commit: failingCommit) } catch { threwL2 = true }
        try context.save()
        let medL2 = try context.fetch(FetchDescriptor<Medication>()).first { $0.id == medL.id }
        record(threwL2 && medL2?.timesMinutes == [450], "update_med 保存失败→DB 回滚")
        // L3 update_meal 成功:明细/餐次/日期替换
        guard let mealL = try context.fetch(FetchDescriptor<MealRecord>()).first(where: { $0.id == mealKL.id }) else {
            record(false, "update_meal 前置失败:未找到保留的午餐记录")
            return
        }
        var opL3 = AssistantOperation(type: "update_meal")
        opL3.targetID = mealL.id.uuidString
        opL3.foods = [AssistantFood(name: "事务测试晚餐改", kcal: 800, protein: 25, carbs: 90, fat: 20, portion: "一份")]
        opL3.mealType = "dinner"; opL3.date = AppFormat.isoDate.string(from: now.addingDays(1))
        let textL3 = "把那餐改成事务测试晚餐改 800 千卡，改成明天的晚餐"
        let pL3 = try prepared(opL3, userText: textL3, meals: try context.fetch(FetchDescriptor<MealRecord>()), now: now)
        _ = try AssistantActionStore.apply(pL3, userText: textL3, hasImage: false, context: context, now: now)
        let mealLAfter = try context.fetch(FetchDescriptor<MealRecord>()).first { $0.id == mealL.id }
        let l3OK = mealLAfter?.mealType == .dinner && mealLAfter?.items.first?.name == "事务测试晚餐改"
            && (mealLAfter?.items.first?.kcal ?? 0) == 800 && mealLAfter.map({ cal.isDate($0.date, inSameDayAs: now.addingDays(1)) }) == true
        record(l3OK, "update_meal 成功→明细/餐次/日期替换")
        // L4 保存失败注入→回滚
        var opL4 = AssistantOperation(type: "update_meal")
        opL4.targetID = mealL.id.uuidString
        opL4.foods = [AssistantFood(name: "事务测试晚餐改", kcal: 900, protein: 25, carbs: 90, fat: 20, portion: "一份")]
        let pL4 = try prepared(opL4, userText: "改成 900 千卡", meals: try context.fetch(FetchDescriptor<MealRecord>()), now: now)
        var threwL4 = false
        do { _ = try AssistantActionStore.apply(pL4, userText: "改成 900 千卡", hasImage: false, context: context, now: now, commit: failingCommit) } catch { threwL4 = true }
        try context.save()
        let mealL4 = try context.fetch(FetchDescriptor<MealRecord>()).first { $0.id == mealL.id }
        record(threwL4 && (mealL4?.items.first?.kcal ?? 0) == 800, "update_meal 保存失败→DB 回滚")
        // L5 update_plan 成功:新增时段(整组)
        guard let planL = try context.fetch(FetchDescriptor<ScheduleItem>()).first(where: { $0.id == plan.id }) else {
            record(false, "update_plan 前置失败:未找到事务测试计划")
            return
        }
        var opL5 = AssistantOperation(type: "update_plan")
        opL5.targetID = planL.id.uuidString; opL5.start = "21:30"; opL5.end = "22:00"
        let pL5 = try prepared(opL5, userText: "事务测试计划安排到晚上九点半", schedules: try context.fetch(FetchDescriptor<ScheduleItem>()), now: now)
        _ = try AssistantActionStore.apply(pL5, userText: "事务测试计划安排到晚上九点半", hasImage: false, context: context, now: now)
        let planLAfter = try context.fetch(FetchDescriptor<ScheduleItem>()).first { $0.id == planL.id }
        record(planLAfter?.planHasTime == true && planLAfter?.startMinute == 1290 && planLAfter?.endMinute == 1320, "update_plan 成功→新增时段(整组)")
        // L6 保存失败注入→回滚
        var opL6 = AssistantOperation(type: "update_plan")
        opL6.targetID = planL.id.uuidString; opL6.start = "23:00"; opL6.end = "23:30"
        let pL6 = try prepared(opL6, userText: "事务测试计划改到二十三点", schedules: try context.fetch(FetchDescriptor<ScheduleItem>()), now: now)
        var threwL6 = false
        do { _ = try AssistantActionStore.apply(pL6, userText: "事务测试计划改到二十三点", hasImage: false, context: context, now: now, commit: failingCommit) } catch { threwL6 = true }
        try context.save()
        let planL6 = try context.fetch(FetchDescriptor<ScheduleItem>()).first { $0.id == planL.id }
        record(threwL6 && planL6?.startMinute == 1290, "update_plan 保存失败→DB 回滚")
    }
}
