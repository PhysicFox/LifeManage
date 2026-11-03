import Foundation
import SwiftUI

// MARK: - Date

extension Date {
    var startOfDay: Date {
        Calendar.current.startOfDay(for: self)
    }

    /// 本周周一 0 点
    var startOfWeek: Date {
        let cal = Calendar.current
        let day = cal.startOfDay(for: self)
        let wd = cal.component(.weekday, from: day) // 1=周日 ... 7=周六
        let daysFromMonday = wd == 1 ? 6 : wd - 2
        return cal.date(byAdding: .day, value: -daysFromMonday, to: day) ?? day
    }

    /// 周一=1 ... 周日=7
    var mondayBasedWeekday: Int {
        let wd = Calendar.current.component(.weekday, from: self)
        return wd == 1 ? 7 : wd - 1
    }

    func addingDays(_ days: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: days, to: self) ?? self
    }

    func addingMinutes(_ minutes: Int) -> Date {
        Calendar.current.date(byAdding: .minute, value: minutes, to: self) ?? self
    }

    var asTimeString: String {
        AppFormat.time.string(from: self)
    }

    var asShortDateString: String {
        AppFormat.shortDate.string(from: self)
    }

    /// 生成周间隔查询用的起始/结束
    func weekIntervalDays() -> [Date] {
        (0..<7).map { startOfWeek.addingDays($0) }
    }
}

extension Calendar {
    /// 在某天的指定"分钟数"处生成日期
    func date(atMinutesFromMidnight minutes: Int, of day: Date) -> Date? {
        guard (0..<1440).contains(minutes) else { return nil }
        return date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day)
    }

    func date(atHour hour: Int, minute: Int, of day: Date) -> Date? {
        var comps = DateComponents()
        comps.year = component(.year, from: day)
        comps.month = component(.month, from: day)
        comps.day = component(.day, from: day)
        comps.hour = hour
        comps.minute = minute
        return date(from: comps)
    }
}

enum AppFormat {
    static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    static let shortDate: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M月d日"
        return f
    }()

    static let isoDate: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static let weekdayNames: [String] = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]

    static func weekdayName(_ mondayBased: Int) -> String {
        guard (1...7).contains(mondayBased) else { return "" }
        return weekdayNames[mondayBased - 1]
    }
}

// MARK: - Int / Double

extension Int {
    /// 分钟数 -> "08:00"
    var asClockText: String {
        let normalized = ((self % 1440) + 1440) % 1440
        return String(format: "%02d:%02d", normalized / 60, normalized % 60)
    }
}

extension Double {
    /// 保留 0-1 位小数的紧凑文本
    var smartText: String {
        if self.isFinite && abs(self.rounded() - self) < 0.05 && abs(self) < Double(Int.max) {
            return String(Int(self.rounded()))
        }
        return String(format: "%.1f", self)
    }

    var kcalText: String {
        String(format: "%.0f", self)
    }
}

// MARK: - 用药提示文本

extension TimeInterval {
    /// 描述距离某时间点还剩多久,如 "2小时后"
    func untilText() -> String {
        let minutes = Int(self / 60)
        if minutes < 0 { return "已过" }
        if minutes < 60 { return "\(minutes)分钟后" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)小时后" }
        return "\(hours / 24)天后"
    }
}
