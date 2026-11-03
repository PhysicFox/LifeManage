import Foundation
import SwiftData
import SwiftUI

// MARK: - 枚举

enum ScheduleKind: Int, CaseIterable, Codable {
    case course = 0
    case activity = 1
    case other = 2

    var displayName: String {
        switch self {
        case .course: return "课程"
        case .activity: return "活动"
        case .other: return "其他"
        }
    }

    var iconName: String {
        switch self {
        case .course: return "book.fill"
        case .activity: return "star.fill"
        case .other: return "circle.fill"
        }
    }

    /// 默认颜色(hex),AI 解析与手动新建时按类型自动分配
    var defaultColorHex: String {
        switch self {
        case .course: return "#5B8DEF"
        case .activity: return "#F5A623"
        case .other: return "#8E8E93"
        }
    }
}

enum ScheduleSource: Int, Codable {
    case manual = 0
    case aiParsed = 1
    case calendarImport = 2
}

enum MealType: Int, CaseIterable, Codable {
    case breakfast = 0
    case lunch = 1
    case dinner = 2
    case snack = 3

    var displayName: String {
        switch self {
        case .breakfast: return "早餐"
        case .lunch: return "午餐"
        case .dinner: return "晚餐"
        case .snack: return "加餐"
        }
    }

    var iconName: String {
        switch self {
        case .breakfast: return "sun.horizon.fill"
        case .lunch: return "sun.max.fill"
        case .dinner: return "moon.stars.fill"
        case .snack: return "cup.and.saucer.fill"
        }
    }
}

enum UserSex: Int, CaseIterable {
    case female = 0
    case male = 1
    case other = 2

    var displayName: String {
        switch self {
        case .female: return "女"
        case .male: return "男"
        case .other: return "其他"
        }
    }
}

enum ActivityLevel: Int, CaseIterable {
    case sedentary = 0
    case light = 1
    case moderate = 2
    case high = 3

    var displayName: String {
        switch self {
        case .sedentary: return "久坐(很少运动)"
        case .light: return "轻度(每周 1-3 次)"
        case .moderate: return "中度(每周 3-5 次)"
        case .high: return "高强度(几乎每天)"
        }
    }

    /// 公式估算 BMR 时的活动系数(仅在没有 Apple Watch 数据时兜底使用)
    var factor: Double {
        switch self {
        case .sedentary: return 1.2
        case .light: return 1.375
        case .moderate: return 1.55
        case .high: return 1.725
        }
    }
}

enum NutritionGoal: Int, CaseIterable {
    case lose = 0
    case maintain = 1
    case gain = 2

    var displayName: String {
        switch self {
        case .lose: return "减脂"
        case .maintain: return "维持"
        case .gain: return "增肌"
        }
    }
}

// MARK: - 日程

/// 一条日程:课程(每周重复)或临时活动(单次)。
@Model
final class ScheduleItem {
    var id: UUID = UUID()
    var title: String = ""
    var kindRaw: Int = ScheduleKind.activity.rawValue
    var location: String = ""
    var note: String = ""
    var colorHex: String = "#5B8DEF"

    /// 每周重复(课程)时为 true
    var isRecurring: Bool = false
    /// 重复日程:星期几(1=周一 ... 7=周日)
    var weekday: Int = 1
    /// 重复日程:开始/结束的"当天第几分钟"
    var startMinute: Int = 480
    var endMinute: Int = 570

    // 计划与日程共用同一条记录，旧日程默认不是计划。
    var isPlan: Bool = false
    var planScopeRaw: Int = 0 // 0=某天，1=某周
    var planHasTime: Bool = false
    var planRepeatRaw: Int = 0 // 0=单次，1=每天，2=每周
    var planAnchorDate: Date? = nil
    var planEndDate: Date? = nil
    var planWeekdays: [Int] = []

    /// 单次日程:具体的起止时间
    var eventStart: Date = Date()
    var eventEnd: Date = Date().addingTimeInterval(3600)

    var sourceRaw: Int = ScheduleSource.manual.rawValue
    var createdAt: Date = Date()
    /// 限定上课周次(学期第 N 周 ~ 第 M 周);false = 整学期
    var weekRangeEnabled: Bool = false
    var weekStart: Int = 1
    var weekEnd: Int = 18
    /// 单次跳过的具体日期(以当天 0 点存储),用于"本次不上课/调课"
    var skipDates: [Date] = []

    init() {}

    var kind: ScheduleKind {
        get { ScheduleKind(rawValue: kindRaw) ?? .other }
        set { kindRaw = newValue.rawValue }
    }

    var source: ScheduleSource {
        get { ScheduleSource(rawValue: sourceRaw) ?? .manual }
        set { sourceRaw = newValue.rawValue }
    }

    var color: Color {
        Color(hex: colorHex)
    }

    /// 该日程在某天是否出现,并给出具体起止时间
    func instance(on date: Date, calendar: Calendar = .current) -> ScheduleInstance? {
        if isPlan {
            guard planHasTime, PlannerEngine.occurs(self, on: date, calendar: calendar),
                  let start = calendar.date(atMinutesFromMidnight: startMinute, of: date),
                  let end = calendar.date(atMinutesFromMidnight: endMinute, of: date), end > start else { return nil }
            return ScheduleInstance(item: self, start: start, end: end)
        }
        if isRecurring {
            let mondayBased = date.mondayBasedWeekday
            guard mondayBased == weekday else { return nil }
            // 限定周次:设置了学期第一周才生效
            if weekRangeEnabled, let start = ScheduleItem.semesterStart,
               let week = ScheduleItem.weekNumberOf(date, semesterStart: start),
               !(weekStart...weekEnd).contains(week) {
                return nil
            }
            // 单次跳过(调课/停课一次)
            if skipDates.contains(where: { calendar.isDate($0, inSameDayAs: date) }) {
                return nil
            }
            guard let start = calendar.date(byAdding: .minute, value: startMinute, to: calendar.startOfDay(for: date)),
                  let end = calendar.date(byAdding: .minute, value: endMinute, to: calendar.startOfDay(for: date)) else { return nil }
            return ScheduleInstance(item: self, start: start, end: end)
        } else {
            guard calendar.isDate(eventStart, inSameDayAs: date) else { return nil }
            return ScheduleInstance(item: self, start: eventStart, end: eventEnd)
        }
    }

    /// 用于周视图网格的展示描述
    var timeText: String {
        if isPlan { return planHasTime ? "\(startMinute.asClockText) - \(endMinute.asClockText)" : "未安排时段" }
        if isRecurring {
            return "\(startMinute.asClockText) - \(endMinute.asClockText)"
        } else {
            return "\(eventStart.asTimeString) - \(eventEnd.asTimeString)"
        }
    }
}

extension ScheduleItem {
    /// 学期第一周的周一(存 UserDefaults;nil = 未设置)
    static var semesterStart: Date? {
        UserDefaults.standard.object(forKey: "schedule.semesterStart") as? Date
    }

    static func setSemesterStart(_ date: Date) {
        UserDefaults.standard.set(date.startOfWeek, forKey: "schedule.semesterStart")
    }

    /// 某日期处于学期第几周(以学期第一周的周一为第 1 周起点);早于第 1 周返回 nil
    static func weekNumberOf(_ date: Date, semesterStart start: Date) -> Int? {
        let days = Calendar.current.dateComponents([.day], from: start.startOfWeek, to: date.startOfWeek).day ?? 0
        let week = days / 7 + 1
        return week >= 1 ? week : nil
    }

    /// 快捷创建单次日程(返回新对象,由调用方 insert)
    static func makeOneOff(
        title: String,
        start: Date,
        durationMinutes: Int,
        location: String = "",
        kind: ScheduleKind = .activity,
        colorHex: String = "#F5A623"
    ) -> ScheduleItem {
        let item = ScheduleItem()
        item.title = title
        item.kind = kind
        item.isRecurring = false
        item.eventStart = start
        item.eventEnd = start.addingTimeInterval(TimeInterval(durationMinutes * 60))
        item.location = location
        item.colorHex = colorHex
        item.source = .manual
        return item
    }
}

/// 日程在某一天的一个具体出现
struct ScheduleInstance: Identifiable {
    var id: UUID { item.id }
    let item: ScheduleItem
    let start: Date
    let end: Date

    var durationMinutes: Int {
        Int(end.timeIntervalSince(start) / 60)
    }
}

// MARK: - 饮食

struct FoodItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    /// 份量描述,如 "一碗(约200g)"
    var portion: String
    var kcal: Double
    var protein: Double
    var carbs: Double
    var fat: Double

    init(id: UUID = UUID(), name: String = "", portion: String = "",
         kcal: Double = 0, protein: Double = 0, carbs: Double = 0, fat: Double = 0) {
        self.id = id
        self.name = name
        self.portion = portion
        self.kcal = kcal
        self.protein = protein
        self.carbs = carbs
        self.fat = fat
    }

    private enum CodingKeys: String, CodingKey { case id, name, portion, kcal, protein, carbs, fat }

    /// 宽容解码:AI 偶尔会把数字写成字符串,或漏掉字段
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        portion = (try? c.decodeIfPresent(String.self, forKey: .portion)) ?? ""
        kcal = Self.number(c, .kcal)
        protein = Self.number(c, .protein)
        carbs = Self.number(c, .carbs)
        fat = Self.number(c, .fat)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(portion, forKey: .portion)
        try c.encode(kcal, forKey: .kcal)
        try c.encode(protein, forKey: .protein)
        try c.encode(carbs, forKey: .carbs)
        try c.encode(fat, forKey: .fat)
    }

    private static func number(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Double {
        if let d = try? c.decode(Double.self, forKey: key) { return d.isFinite ? d : 0 }
        if let s = try? c.decode(String.self, forKey: key) {
            let cleaned = s.replacingOccurrences(of: "g", with: "").replacingOccurrences(of: "千卡", with: "")
            return Double(cleaned) ?? 0
        }
        return 0
    }
}

@Model
final class MealRecord {
    var id: UUID = UUID()
    var date: Date = Date()
    var mealTypeRaw: Int = MealType.lunch.rawValue
    var note: String = ""
    /// 食物明细以 JSON 形式存储
    var itemsData: Data? = nil
    /// 餐食照片在 Documents/Meals 下的文件名
    var imageFileName: String? = nil
    /// 可选字段默认值保证已有饮食记录可迁移。
    var afterImageFileName: String? = nil
    var diningPlace: String = ""
    var latitude: Double? = nil
    var longitude: Double? = nil
    var priceCents: Int? = nil
    var analysisAdvice: String = ""
    var usedPhotoComparison: Bool = false
    /// AI 原始返回(调试用)
    var aiRawText: String? = nil
    var createdAt: Date = Date()

    init() {}

    var mealType: MealType {
        get { MealType(rawValue: mealTypeRaw) ?? .snack }
        set { mealTypeRaw = newValue.rawValue }
    }

    var items: [FoodItem] {
        get {
            guard let data = itemsData else { return [] }
            return (try? JSONDecoder().decode([FoodItem].self, from: data)) ?? []
        }
        set {
            itemsData = try? JSONEncoder().encode(newValue)
        }
    }

    var totalKcal: Double { items.reduce(0) { $0 + $1.kcal } }
    var totalProtein: Double { items.reduce(0) { $0 + $1.protein } }
    var totalCarbs: Double { items.reduce(0) { $0 + $1.carbs } }
    var totalFat: Double { items.reduce(0) { $0 + $1.fat } }
}

// MARK: - 用药

enum MedicationCycle: Int, CaseIterable, Identifiable {
    case daily = 0, weekdays = 1, interval = 2
    var id: Int { rawValue }
    var name: String {
        switch self {
        case .daily: return "每天"
        case .weekdays: return "每周指定日期"
        case .interval: return "每隔 N 天"
        }
    }
}

@Model
final class Medication {
    var id: UUID = UUID()
    var name: String = ""
    /// 剂量描述,如 "1 片" "5ml"
    var dosage: String = ""
    /// 每天服药时间点列表(当天第几分钟),如 [480, 1200]
    var timesMinutes: [Int] = []
    var isActive: Bool = true
    var note: String = ""
    var createdAt: Date = Date()
    // 新增字段均有默认值，旧的每日用药记录可自动迁移。
    var cycleRaw: Int = 0
    var intervalDays: Int = 2
    var weekdays: [Int] = [] // 1=周一，7=周日
    var startDate: Date? = nil
    var endDate: Date? = nil

    init() {}

    var cycle: MedicationCycle {
        get { MedicationCycle(rawValue: cycleRaw) ?? .daily }
        set { cycleRaw = newValue.rawValue }
    }
    var sortedTimes: [Int] { Array(Set(timesMinutes.filter { (0..<1440).contains($0) })).sorted() }

    var cycleText: String {
        switch cycle {
        case .daily: return "每天"
        case .weekdays: return weekdays.sorted().map(AppFormat.weekdayName).joined(separator: "、")
        case .interval: return "每隔 \(max(intervalDays, 1)) 天"
        }
    }

    func isScheduled(on date: Date, calendar: Calendar = .current) -> Bool {
        guard isActive else { return false }
        let day = calendar.startOfDay(for: date)
        let anchor = calendar.startOfDay(for: startDate ?? createdAt)
        if startDate != nil && day < anchor { return false }
        if let endDate, day > calendar.startOfDay(for: endDate) { return false }
        switch cycle {
        case .daily: return true
        case .weekdays:
            let weekday = (calendar.component(.weekday, from: day) + 5) % 7 + 1
            return weekdays.contains(weekday)
        case .interval:
            let delta = calendar.dateComponents([.day], from: anchor, to: day).day ?? -1
            return delta >= 0 && delta % max(intervalDays, 1) == 0
        }
    }

    var timesText: String {
        sortedTimes.map { $0.asClockText }.joined(separator: "、")
    }
}

/// 一次服药(或跳过)记录
@Model
final class MedicationLog {
    var id: UUID = UUID()
    var medicationID: UUID = UUID()
    var medicationName: String = ""
    /// 计划服药的时间点
    var scheduledAt: Date = Date()
    /// true=已服 false=跳过
    var taken: Bool = true
    var actedAt: Date = Date()

    init() {}

    init(medicationID: UUID, medicationName: String, scheduledAt: Date, taken: Bool, actedAt: Date) {
        self.medicationID = medicationID
        self.medicationName = medicationName
        self.scheduledAt = scheduledAt
        self.taken = taken
        self.actedAt = actedAt
    }
}

// MARK: - 邮箱账号

enum MailProvider: Int, CaseIterable {
    case netease163 = 0
    case netease126 = 1
    case qq = 2
    case outlook = 3
    case custom = 4   // 学校/企业邮箱(自填服务器)

    var displayName: String {
        switch self {
        case .netease163: return "网易 163"
        case .netease126: return "网易 126"
        case .qq: return "QQ 邮箱"
        case .outlook: return "Outlook/Office365"
        case .custom: return "学校/企业邮箱"
        }
    }

    var defaultHost: String {
        switch self {
        case .netease163: return "imap.163.com"
        case .netease126: return "imap.126.com"
        case .qq: return "imap.qq.com"
        case .outlook: return "outlook.office365.com"
        case .custom: return ""
        }
    }

    var defaultPort: Int { 993 }

    /// 授权码获取引导
    var guide: String {
        switch self {
        case .netease163, .netease126:
            return "网页登录邮箱 → 设置 → POP3/SMTP/IMAP → 开启 IMAP/SMTP 服务 → 生成「授权码」(不是登录密码)"
        case .qq:
            return "网页登录 QQ 邮箱 → 设置 → 账号 → 开启「IMAP/SMTP 服务」→ 用手机短信验证后获得「授权码」"
        case .outlook:
            return "微软已逐步关闭普通密码的 IMAP 登录:个人 Outlook 账号可能无法用密码直连(会报「登录失败」);学校/单位托管的 Office365 邮箱视管理员策略而定,请先用「测试连接」验证。"
        case .custom:
            return "向学校 IT 或邮箱管理员询问 IMAP 服务器地址(一般为 imap.学校域名.edu.cn),端口 993,密码即邮箱登录密码。国内高校常见 Coremail 系统,一般直接支持密码登录。"
        }
    }
}

/// 一个 IMAP 邮箱账号(密码/授权码存钥匙串,不入库)
@Model
final class MailAccount {
    var id: UUID = UUID()
    var providerRaw: Int = MailProvider.custom.rawValue
    /// 用户可见名称,如 "学校邮箱"
    var displayName: String = ""
    var email: String = ""
    var host: String = ""
    var port: Int = 993
    var isActive: Bool = true
    var createdAt: Date = Date()
    var lastSync: Date? = nil

    init() {}

    var provider: MailProvider {
        get { MailProvider(rawValue: providerRaw) ?? .custom }
        set { providerRaw = newValue.rawValue }
    }
}

// MARK: - 已知邮件(持久化:刷新/重启不丢,决策可保留)

@Model
final class KnownMail {
    /// 唯一键 = "accountID-uid"
    var key: String = ""
    var accountID: UUID = UUID()
    var accountName: String = ""
    var uid: Int = 0
    var messageID: String = ""
    var fromName: String = ""
    var fromAddress: String = ""
    var subject: String = ""
    var snippet: String = ""
    var date: Date? = nil
    var isSeen: Bool = true
    /// "unset"(未定级,待 AI)/ "focus" / "normal" / "ignore"
    var level: String = "unset"
    var reason: String = ""
    /// 手动标定:为 true 时刷新与 AI 都不覆盖
    var pinned: Bool = false
    var updatedAt: Date = Date()

    init() {}

    init(key: String, accountID: UUID, accountName: String, uid: Int, messageID: String,
         fromName: String, fromAddress: String, subject: String, snippet: String,
         date: Date?, isSeen: Bool) {
        self.key = key
        self.accountID = accountID
        self.accountName = accountName
        self.uid = uid
        self.messageID = messageID
        self.fromName = fromName
        self.fromAddress = fromAddress
        self.subject = subject
        self.snippet = snippet
        self.date = date
        self.isSeen = isSeen
        self.updatedAt = Date()
    }

    /// 转回展示层使用的 FetchedMail
    var asFetched: FetchedMail {
        FetchedMail(
            accountID: accountID,
            accountName: accountName,
            uid: uid,
            messageID: messageID,
            fromName: fromName,
            fromAddress: fromAddress,
            subject: subject,
            date: date,
            isSeen: isSeen,
            snippet: snippet
        )
    }
}

// MARK: - 偏好设置键

enum PrefKeys {
    static let sex = "profile.sex"                // Int: UserSex
    static let birthYear = "profile.birthYear"    // Int
    static let heightCm = "profile.heightCm"      // Double
    static let weightKg = "profile.weightKg"      // Double
    static let activityLevel = "profile.activityLevel" // Int: ActivityLevel
    static let goal = "nutrition.goal"            // Int: NutritionGoal
    static let customTargetEnabled = "nutrition.customTargetEnabled"
    static let customTargetKcal = "nutrition.customTargetKcal"
    static let bmrSource = "nutrition.bmrSource"  // Int: 0=健康 1=公式 2=医院实测
    static let measuredBMR = "nutrition.measuredBMR"
    static let measuredBMRDate = "nutrition.measuredBMRDate"
    static let customMacrosEnabled = "nutrition.customMacrosEnabled"
    static let proteinTarget = "nutrition.proteinTarget"
    static let carbsTarget = "nutrition.carbsTarget"
    static let fatTarget = "nutrition.fatTarget"
    static let nutritionRevision = "nutrition.revision"
    static let aiVisionModel = "ai.visionModel"   // String
    static let aiTextModel = "ai.textModel"       // String
    static let hkRequested = "flags.hkRequested"  // Bool: 是否已发起过健康授权
}

// MARK: - 计划完成记录（重复计划每一天／每周分别记录）
@Model
final class PlanCompletion {
    var id: UUID = UUID()
    var itemID: UUID = UUID()
    var periodDate: Date = Date()
    var scopeRaw: Int = 0
    var completedAt: Date = Date()
    init() {}
    init(itemID: UUID, periodDate: Date, scopeRaw: Int = 0) { self.itemID = itemID; self.periodDate = periodDate; self.scopeRaw = scopeRaw }
}

// MARK: - 本机 AI 对话记录
@Model
final class ChatMessageRecord {
    var id: UUID = UUID()
    var roleRaw: String = "user"
    var text: String = ""
    var modeRaw: Int = 0
    var createdAt: Date = Date()
    @Attribute(.externalStorage) var imageData: Data? = nil
    init() {}
}

/// 保存代谢设置的生效时间；历史饮食/健康能量仍从原记录实时汇总。
@Model
final class EnergySettingsRecord {
    var id: UUID = UUID()
    var effectiveAt: Date = Date()
    var bmrSource: Int = 0
    var formulaBMR: Double = 0
    var measuredBMR: Double? = nil
    var measuredAt: Date? = nil
    var activityFactor: Double = 1.375
    init() {}
}
