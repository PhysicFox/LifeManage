import Foundation
import EventKit

/// 读取 iPhone 系统日历,用于把已有事件导入为应用内日程
final class CalendarService: ObservableObject {
    static let shared = CalendarService()

    private let store = EKEventStore()

    @Published var accessGranted = false

    func requestAccess() async -> Bool {
        do {
            let granted = try await store.requestFullAccessToEvents()
            await MainActor.run { accessGranted = granted }
            return granted
        } catch {
            await MainActor.run { accessGranted = false }
            return false
        }
    }

    /// 读取时间范围内的非全天事件
    func events(from: Date, to: Date) -> [EKEvent] {
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        return store.events(matching: predicate)
            .filter { !$0.isAllDay }
            .sorted { $0.startDate < $1.startDate }
    }

    /// EKEvent -> 应用内日程
    static func scheduleItem(from event: EKEvent) -> ScheduleItem {
        let item = ScheduleItem()
        item.title = event.title ?? "(无标题)"
        item.isRecurring = false
        item.eventStart = event.startDate
        item.eventEnd = max(event.endDate, event.startDate.addingTimeInterval(15 * 60))
        item.location = event.location ?? ""
        item.note = event.notes ?? ""
        item.source = .calendarImport
        item.kind = .activity
        return item
    }
}
