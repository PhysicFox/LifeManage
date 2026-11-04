import SwiftUI
import SwiftData

/// 全局 SwiftData 容器。
/// 通知回调(AppDelegate)也需要访问数据库,因此放在静态位置共享。
enum Persistence {
    static let container: ModelContainer = {
        let schema = Schema([
            ScheduleItem.self,
            MealRecord.self,
            Medication.self,
            MedicationLog.self,
            MailAccount.self,
            KnownMail.self,
            PlanCompletion.self,
            ChatMessageRecord.self,
            EnergySettingsRecord.self,
        ])
        // UI 测试隔离：-uitest-in-memory 使用内存数据库，不触碰真实数据
        if ProcessInfo.processInfo.arguments.contains("-uitest-in-memory") {
            let config = ModelConfiguration(isStoredInMemoryOnly: true)
            return try! ModelContainer(for: schema, configurations: [config])
        }
        let config = ModelConfiguration(isStoredInMemoryOnly: false)
        do {
            return try ModelContainer(for: schema, configurations: [config])
        } catch {
            fatalError("无法初始化本地数据库: \(error)")
        }
    }()
}

@main
struct LifeManagerApp: App {
    @ObservedObject private var notifications = NotificationService.shared
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // 自动化自检探针(仅 -selftest 启动参数时执行)
        SelfTest.runIfNeeded()
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .modelContainer(Persistence.container)
                .alert(item: $notifications.confirmation) { item in
                    Alert(title: Text("确认服药"),
                          message: Text("\(item.name) · \(item.scheduledAt.asShortDateString) \(item.scheduledAt.asTimeString)\n确认已经服用后再记录。"),
                          primaryButton: .default(Text("确认已服用"), action: { notifications.record(item, taken: true) }),
                          secondaryButton: .cancel(Text("稍后")))
                }
        }
    }
}
