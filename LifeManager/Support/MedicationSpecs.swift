import Foundation

struct MedicationReminderSpec {
    let identifier: String
    let title: String
    let body: String
    let hour: Int
    let minute: Int
    let medID: UUID
    let medName: String
    let minutes: Int
    var weekday: Int? = nil // 系统格式：1=周日
    var scheduledAt: Date? = nil // 一次性提醒必须保存原计划日期
    var repeats: Bool { scheduledAt == nil }

    var dateComponents: DateComponents {
        var result = DateComponents()
        if let scheduledAt {
            result = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: scheduledAt)
        }
        if scheduledAt == nil {
            result.hour = hour
            result.minute = minute
        }
        result.weekday = weekday
        return result
    }
    func nextDate(after now: Date, calendar: Calendar = .current) -> Date? {
        scheduledAt ?? calendar.nextDate(after: now, matching: dateComponents, matchingPolicy: .nextTime)
    }
}

enum MedicationSpecs {
    /// 每天/每周的无截止计划使用系统重复提醒；自定间隔和疗程使用准确日期。
    static func specs(for med: Medication, now: Date = Date(), limit: Int = 60,
                      calendar: Calendar = .current) -> [MedicationReminderSpec] {
        guard med.isActive, !med.name.isEmpty, !med.sortedTimes.isEmpty, limit > 0 else { return [] }
        func spec(_ minutes: Int, weekday: Int? = nil, date: Date? = nil) -> MedicationReminderSpec {
            let suffix = date.map { "-\(Int($0.timeIntervalSince1970))" } ?? weekday.map { "-w\($0)" } ?? ""
            return MedicationReminderSpec(
                identifier: "med-\(med.id.uuidString)-\(minutes)\(suffix)", title: "服药提醒",
                body: "该服用 \(med.name)（\(med.dosage)）了", hour: minutes / 60, minute: minutes % 60,
                medID: med.id, medName: med.name, minutes: minutes, weekday: weekday, scheduledAt: date)
        }
        let started = med.startDate.map { calendar.startOfDay(for: $0) <= calendar.startOfDay(for: now) } ?? true
        if med.endDate == nil && started {
            if med.cycle == .daily { return med.sortedTimes.map { spec($0) } }
            if med.cycle == .weekdays {
                return Array(Set(med.weekdays)).filter { (1...7).contains($0) }.sorted().flatMap { day in
                    med.sortedTimes.map { spec($0, weekday: day % 7 + 1) }
                }
            }
        }
        var result: [MedicationReminderSpec] = []
        var day = calendar.startOfDay(for: max(now, med.startDate ?? now))
        // 足够容纳 limit 次最稀疏间隔，不用秒数计算天数，避免夏令时漂移。
        let horizon = limit * max(7, min(max(med.intervalDays, 1), 365)) + 7
        for _ in 0..<horizon {
            if let end = med.endDate, day > calendar.startOfDay(for: end) { break }
            if med.isScheduled(on: day, calendar: calendar) {
                for minutes in med.sortedTimes {
                    if let date = calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day), date > now {
                        result.append(spec(minutes, date: date))
                        if result.count == limit { return result }
                    }
                }
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return result
    }
}
