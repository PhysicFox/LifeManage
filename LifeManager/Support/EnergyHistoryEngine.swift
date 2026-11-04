import Foundation

enum EnergyHistoryPeriod: String, CaseIterable, Identifiable {
    case day = "日", week = "周", month = "月"
    var id: String { rawValue }
    var currentTitle: String { self == .day ? "今天" : (self == .week ? "本周" : "本月") }
    var previousTitle: String { self == .day ? "前一天" : (self == .week ? "上一周" : "上个月") }
    var nextTitle: String { self == .day ? "后一天" : (self == .week ? "下一周" : "下个月") }
    func interval(containing date: Date, calendar: Calendar = .current) -> DateInterval {
        let day = calendar.startOfDay(for: date)
        switch self {
        case .day: return DateInterval(start: day, end: calendar.date(byAdding: .day, value: 1, to: day)!)
        case .week:
            let start = PlannerEngine.weekStart(day, calendar: calendar)
            return DateInterval(start: start, end: calendar.date(byAdding: .day, value: 7, to: start)!)
        case .month: return calendar.dateInterval(of: .month, for: day)!
        }
    }
    func moved(from anchor: Date, by direction: Int, calendar: Calendar = .current) -> Date {
        let start = interval(containing: anchor, calendar: calendar).start
        return calendar.date(byAdding: self == .month ? .month : .day,
            value: direction * (self == .week ? 7 : 1), to: start) ?? anchor
    }
    func elapsedRange(containing anchor: Date, now: Date = Date(), calendar: Calendar = .current) -> (start: Date, last: Date, count: Int) {
        let range = interval(containing: min(anchor, now), calendar: calendar)
        let last = min(calendar.startOfDay(for: now), calendar.date(byAdding: .day, value: -1, to: range.end)!)
        return (range.start, last, (calendar.dateComponents([.day], from: range.start, to: last).day ?? 0) + 1)
    }
}

struct EnergyHistoryTotals {
    let days: [EnergyHistoryDay]
    /// 摄入和消耗必须使用同一组有记录且可计算的日期，避免漏记日放大周期缺口。
    var included: [EnergyHistoryDay] { days.filter { $0.gap != nil } }
    var intake: Double { included.reduce(0) { $0 + $1.intake } }
    var burn: Double { included.reduce(0) { $0 + ($1.totalBurn ?? 0) } }
    var gap: Double? { included.isEmpty ? nil : burn - intake }
    var status: String {
        guard let gap else { return "暂无可计算差额" }
        if abs(gap) < 0.5 { return "热量平衡" }
        return gap > 0 ? "合计缺口" : "合计盈余"
    }
}


struct EnergyReference: Equatable {
    var source: Int
    var formulaBMR: Double
    var measuredBMR: Double?
    var measuredAt: Date?
    var activityFactor: Double
    static var current: EnergyReference {
        let ud = UserDefaults.standard
        let factor = ActivityLevel(rawValue: (ud.object(forKey: PrefKeys.activityLevel) as? Int) ?? ActivityLevel.light.rawValue)?.factor ?? ActivityLevel.light.factor
        let measured = ud.double(forKey: PrefKeys.measuredBMR)
        return EnergyReference(source: ud.integer(forKey: PrefKeys.bmrSource), formulaBMR: NutritionEngine.currentBMRFormula,
            measuredBMR: measured.isFinite && measured > 0 ? measured : nil,
            measuredAt: ud.object(forKey: PrefKeys.measuredBMRDate) as? Date, activityFactor: factor)
    }
}

extension EnergySettingsRecord {
    var reference: EnergyReference {
        EnergyReference(source: bmrSource, formulaBMR: formulaBMR, measuredBMR: measuredBMR, measuredAt: measuredAt, activityFactor: activityFactor)
    }
}

struct EnergyHistoryDay: Identifiable {
    var id: Date { date }
    let date: Date
    var intake: Double
    var recordedMeals: Int
    var draftMeals: Int
    var basal: Double?
    var active: Double?
    var basalSource: String
    var activeSource: String
    var estimated: Bool
    var reconstructed: Bool
    var referenceDate: Date?
    var measuredAt: Date?
    var totalBurn: Double? { guard let basal, let active else { return nil }; return basal + active }
    /// 正为缺口，负为盈余；无摄入记录不计算。
    var gap: Double? { guard recordedMeals > 0, let totalBurn else { return nil }; return totalBurn - intake }
    var status: String {
        guard let gap else { return recordedMeals == 0 ? "未记录摄入" : "消耗数据不足" }
        if abs(gap) < 0.5 { return "热量平衡" }
        return gap > 0 ? "缺口" : "盈余"
    }
}

enum EnergyHistoryEngine {
    static func days(ending anchor: Date, count: Int, meals: [MealRecord], basal: [Date: Double], active: [Date: Double], references: [EnergySettingsRecord], current: EnergyReference = .current, now: Date = Date(), calendar: Calendar = .current) -> [EnergyHistoryDay] {
        let last = min(calendar.startOfDay(for: anchor), calendar.startOfDay(for: now))
        let start = calendar.date(byAdding: .day, value: -(max(1, count) - 1), to: last) ?? last
        var byDay: [Date: [MealRecord]] = [:]
        for meal in meals { byDay[calendar.startOfDay(for: meal.date), default: []].append(meal) }
        let sorted = references.sorted { $0.effectiveAt < $1.effectiveAt }
        return (0..<max(1, count)).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: start), let next = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
            let record = sorted.last { $0.effectiveAt < min(next, now.addingTimeInterval(0.001)) }
            // 当天尚未结束:全天估算按已过比例折算;完整天不折算;HealthKit 实测值不折算
            let progress: Double? = calendar.isDate(day, inSameDayAs: now) ? max(0, now.timeIntervalSince(day) / 86400) : nil
            func prorate(_ value: Double) -> Double {
                guard let p = progress else { return value }
                return value * min(max(p, 0), 1)
            }
            let reference = record?.reference ?? current
            let dayMeals = byDay[day] ?? [], recorded = dayMeals.filter { !$0.items.isEmpty }
            var bmr: Double?, activity: Double?, bmrSource = "未取得", activitySource = "未取得", estimated = false
            func valid(_ value: Double?, positive: Bool = false) -> Double? {
                guard let value, value.isFinite, positive ? value > 0 : value >= 0 else { return nil }; return value
            }
            let measured = reference.source == 2 ? valid(reference.measuredBMR, positive: true) : nil
            if let measured { bmr = prorate(measured); bmrSource = "医院实测全天参考" }
            else if reference.source == 0, let health = valid(basal[day], positive: true) { bmr = health; bmrSource = "健康静息能量" }
            else if let formula = valid(reference.formulaBMR, positive: true) { bmr = prorate(formula); bmrSource = "公式估算"; estimated = true }
            if let health = valid(active[day]) { activity = health; activitySource = "健康活动能量" }
            else {
                let base = measured ?? valid(reference.formulaBMR, positive: true)
                if let base, reference.activityFactor.isFinite, reference.activityFactor >= 1 {
                    activity = prorate(base) * (reference.activityFactor - 1); activitySource = "活动系数估算"; estimated = true
                }
            }
            let usedReference = bmrSource != "健康静息能量" || activitySource != "健康活动能量"
            return EnergyHistoryDay(date: day, intake: recorded.reduce(0) { $0 + $1.totalKcal }, recordedMeals: recorded.count,
                draftMeals: dayMeals.count - recorded.count, basal: bmr, active: activity, basalSource: bmrSource, activeSource: activitySource,
                estimated: estimated, reconstructed: record == nil && usedReference, referenceDate: record?.effectiveAt, measuredAt: measured == nil ? nil : reference.measuredAt)
        }
    }
}
