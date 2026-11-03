import Foundation
import UserNotifications
import UIKit
import SwiftData
import Combine

// MARK: - 用药提醒

@MainActor
final class NotificationService: ObservableObject {
    static let shared = NotificationService()

    static let medCategoryID = "MEDICATION_REMINDER"
    static let actionTaken = "ACTION_TAKEN"
    static let actionSkipped = "ACTION_SKIPPED"

    struct Confirmation: Identifiable {
        let medID: UUID
        let name: String
        let scheduledAt: Date
        var id: String { "\(medID)-\(scheduledAt.timeIntervalSince1970)" }
    }
    @Published var confirmation: Confirmation?
    @Published var lastSyncError: String?
    private let center = UNUserNotificationCenter.current()

    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    func registerCategories() {
        let taken = UNNotificationAction(identifier: Self.actionTaken, title: "确认已服用", options: [.authenticationRequired])
        let skipped = UNNotificationAction(identifier: Self.actionSkipped, title: "跳过", options: [])
        let category = UNNotificationCategory(
            identifier: Self.medCategoryID,
            actions: [taken, skipped],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([category])
    }

    /// 串行更新队列，避免快速编辑时旧任务覆盖新计划。
    private var syncTask: Task<Void, Never>?
    @MainActor
    func syncMedicationReminders(meds: [Medication]) {
        let now = Date()
        let specs = meds.flatMap { MedicationSpecs.specs(for: $0, now: now) }
            .sorted { ($0.nextDate(after: now) ?? .distantFuture) < ($1.nextDate(after: now) ?? .distantFuture) }
        let previous = syncTask
        previous?.cancel()
        syncTask = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            lastSyncError = nil
            let pending = await center.pendingNotificationRequests()
            guard !Task.isCancelled else { return }
            let oldIDs = pending.map(\.identifier).filter { $0.hasPrefix("med-") }
            center.removePendingNotificationRequests(withIdentifiers: oldIDs)
            let otherCount = pending.filter { !$0.identifier.hasPrefix("med-") }.count
            // iOS 最多保留 64 条，预留余量并优先安排最近的提醒。
            let capacity = max(0, 60 - otherCount)
            for spec in specs.prefix(capacity) {
                guard !Task.isCancelled else { return }
                let content = UNMutableNotificationContent()
                content.title = spec.title
                content.body = spec.body
                content.sound = .default
                content.categoryIdentifier = Self.medCategoryID
                content.userInfo = ["medID": spec.medID.uuidString, "name": spec.medName, "minutes": spec.minutes]
                if let date = spec.scheduledAt { content.userInfo["scheduledAt"] = date.timeIntervalSince1970 }
                let trigger = UNCalendarNotificationTrigger(dateMatching: spec.dateComponents, repeats: spec.repeats)
                do { try await center.add(UNNotificationRequest(identifier: spec.identifier, content: content, trigger: trigger)) }
                catch { lastSyncError = "部分用药提醒未能加入系统队列，请重新同步。" }
            }
        }
    }

    func waitForSync() async { await syncTask?.value }

    func status() async -> (String, Bool) {
        let settings = await center.notificationSettings()
        let count = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix("med-") }.count
        let allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional || settings.authorizationStatus == .ephemeral
        let text = allowed ? "已允许通知，系统队列有 \(count) 条用药提醒" : "通知未开启，请在系统设置允许 MyDays 通知"
        return (text, allowed)
    }

    func receiveAction(_ identifier: String, confirmation item: Confirmation) {
        switch identifier {
        case Self.actionTaken: record(item, taken: true)
        case Self.actionSkipped: record(item, taken: false)
        case UNNotificationDefaultActionIdentifier: confirmation = item
        default: break
        }
    }

    @discardableResult
    func record(_ confirmation: Confirmation, taken: Bool) -> Bool {
        let context = Persistence.container.mainContext
        let targetID = confirmation.medID
        let existing = (try? context.fetch(FetchDescriptor<MedicationLog>(predicate: #Predicate { $0.medicationID == targetID }))) ?? []
        if existing.contains(where: { Calendar.current.isDate($0.scheduledAt, equalTo: confirmation.scheduledAt, toGranularity: .minute) }) { return true }
        context.insert(MedicationLog(medicationID: targetID, medicationName: confirmation.name, scheduledAt: confirmation.scheduledAt, taken: taken, actedAt: Date()))
        do { try context.save() }
        catch { context.rollback(); lastSyncError = "服药确认保存失败，请重试。"; return false }
        syncMedicationReminders(meds: (try? context.fetch(FetchDescriptor<Medication>())) ?? [])
        return true
    }

}

// MARK: - App 生命周期与通知回调

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        NotificationService.shared.registerCategories()
        return true
    }

    /// App 在前台时也弹出提醒横幅
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .badge]
    }

    /// 点通知本体显示确认；操作按钮明确记为已服或跳过。
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        guard let medIDString = info["medID"] as? String,
              let medID = UUID(uuidString: medIDString),
              let name = info["name"] as? String,
              let minutes = info["minutes"] as? Int else { return }

        let deliveredAt = response.notification.date
        let scheduled = (info["scheduledAt"] as? Double).map { Date(timeIntervalSince1970: $0) }
            ?? Calendar.current.date(atMinutesFromMidnight: minutes, of: deliveredAt) ?? deliveredAt
        await MainActor.run {
            let service = NotificationService.shared
            let confirmation = NotificationService.Confirmation(medID: medID, name: name, scheduledAt: scheduled)
            service.receiveAction(response.actionIdentifier, confirmation: confirmation)
        }
    }
}
