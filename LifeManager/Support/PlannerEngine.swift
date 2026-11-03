import Foundation

enum PlanScope: Int, CaseIterable, Identifiable {
    case day = 0, week = 1
    var id: Int { rawValue }
    var title: String { self == .day ? "当天计划" : "本周工作" }
}
enum PlanRepeat: Int, CaseIterable, Identifiable {
    case once = 0, daily = 1, weekly = 2
    var id: Int { rawValue }
    var title: String {
        switch self { case .once: return "不重复"; case .daily: return "每天"; case .weekly: return "每周" }
    }
}

enum PlannerEngine {
    static func weekStart(_ date: Date, calendar: Calendar = .current) -> Date {
        let day = calendar.startOfDay(for: date)
        let offset = (calendar.component(.weekday, from: day) + 5) % 7
        return calendar.date(byAdding: .day, value: -offset, to: day) ?? day
    }
    static func period(for item: ScheduleItem, on date: Date, calendar: Calendar = .current) -> Date {
        item.planScopeRaw == PlanScope.week.rawValue ? weekStart(date, calendar: calendar) : calendar.startOfDay(for: date)
    }
    static func occurs(_ item: ScheduleItem, on date: Date, calendar: Calendar = .current) -> Bool {
        guard item.isPlan else { return false }
        let target = period(for: item, on: date, calendar: calendar)
        let anchor = period(for: item, on: item.planAnchorDate ?? item.eventStart, calendar: calendar)
        guard target >= anchor else { return false }
        if let end = item.planEndDate, target > period(for: item, on: end, calendar: calendar) { return false }
        if item.skipDates.contains(where: { calendar.isDate($0, inSameDayAs: date) }) { return false }
        let repeatRule = PlanRepeat(rawValue: item.planRepeatRaw) ?? .once
        if item.planScopeRaw == PlanScope.week.rawValue { return repeatRule == .weekly || target == anchor }
        switch repeatRule {
        case .once: return target == anchor
        case .daily: return true
        case .weekly:
            let fallback = (calendar.component(.weekday, from: anchor) + 5) % 7 + 1
            let days = item.planWeekdays.isEmpty ? [fallback] : item.planWeekdays
            return days.contains((calendar.component(.weekday, from: date) + 5) % 7 + 1)
        }
    }
    static func completed(_ item: ScheduleItem, on date: Date, records: [PlanCompletion], calendar: Calendar = .current) -> Bool {
        let target = period(for: item, on: date, calendar: calendar)
        return records.contains { $0.itemID == item.id && $0.scopeRaw == item.planScopeRaw && calendar.isDate($0.periodDate, inSameDayAs: target) }
    }
    static func description(_ item: ScheduleItem) -> String {
        let rule = PlanRepeat(rawValue: item.planRepeatRaw) ?? .once
        if rule == .weekly && item.planScopeRaw == 0 {
            let days = item.planWeekdays.isEmpty ? [(item.planAnchorDate ?? item.eventStart).mondayBasedWeekday] : item.planWeekdays.sorted()
            return days.map(AppFormat.weekdayName).joined(separator: "、")
        }
        return rule.title
    }
}
