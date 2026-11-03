import SwiftUI
import SwiftData

struct RootTabView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var context
    @AppStorage(PrefKeys.nutritionRevision) private var nutritionRevision = 0
    /// UI 自动化:DEBUG 构建下启动参数 -uitest-tab N 可指定初始 Tab(0-4;生产环境恒为 0)
    @State private var tabSelection: Int = {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "-uitest-tab"), index + 1 < args.count,
           let n = Int(args[index + 1]), (0...4).contains(n) {
            return n
        }
        #endif
        return UserDefaults.standard.integer(forKey: "uitest.tab")
    }()

    var body: some View {
        TabView(selection: $tabSelection) {
            TodayView()
                .tabItem { Label("今日", systemImage: "sun.max.fill") }
                .tag(0)
            ScheduleView()
                .tabItem { Label("日程", systemImage: "calendar") }
                .tag(1)
            DietView()
                .tabItem { Label("饮食", systemImage: "fork.knife") }
                .tag(2)
            HealthView()
                .tabItem { Label("运动", systemImage: "figure.run") }
                .tag(3)
            MailView()
                .tabItem { Label("邮件", systemImage: "envelope.fill") }
                .tag(4)
        }
        .task {
            UITestSupport.seedIfNeeded(context: context)
            syncReminders()
            try? EnergyReferenceStore.capture(context: context)
        }
        .onChange(of: nutritionRevision) { _, _ in try? EnergyReferenceStore.capture(context: context) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { syncReminders(); try? EnergyReferenceStore.capture(context: context) }
        }
    }

    private func syncReminders() {
        let meds = (try? context.fetch(FetchDescriptor<Medication>())) ?? []
        NotificationService.shared.syncMedicationReminders(meds: meds)
    }
}
