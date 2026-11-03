import SwiftUI
import SwiftData

struct StorageSettingsView: View {
    @Environment(\.modelContext) private var context
    @State private var report = StorageMaintenance.Report()
    @State private var working = false
    @State private var status: String?

    private func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
    var body: some View {
        Form {
            Section("空间") {
                LabeledContent("可清理缓存与残留", value: bytes(report.reclaimable))
                LabeledContent("餐食照片附件", value: bytes(report.photoBytes))
                Button {
                    Task { await refresh(clear: true) }
                } label: {
                    if working { ProgressView("正在清理…") }
                    else { Label("清理缓存", systemImage: "trash") }
                }.disabled(working)
                if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
            }
            Section("拍照与存储说明") {
                Text(StorageMaintenance.explanation)
                    .font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .navigationTitle("存储与缓存")
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh(clear: false) }
    }
    @MainActor private func refresh(clear: Bool) async {
        guard !working else { return }; working = true
        defer { working = false }
        let references: Set<String>
        do {
            let meals = try context.fetch(FetchDescriptor<MealRecord>())
            references = Set(meals.flatMap { [$0.imageFileName, $0.afterImageFileName].compactMap { $0 } })
        } catch { status = "无法确认照片引用，已停止清理以保留附件。请稍后重试。"; return }
        let result = await StorageMaintenance.inspect(references: references, clear: clear)
        if clear {
            status = "已清理 \(bytes(result.reclaimable))，网络缓存已重置。已保存记录及照片已保留。" + (result.failures > 0 ? "部分文件暂时无法清理，可稍后重试。" : "")
            report = await StorageMaintenance.inspect(references: references)
        } else { report = result }
    }
}
