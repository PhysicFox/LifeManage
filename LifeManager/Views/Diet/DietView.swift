import SwiftUI
import SwiftData

// MARK: - 饮食主页

struct DietView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \MealRecord.date, order: .reverse) private var meals: [MealRecord]

    /// 单一 sheet 路由(避免同视图多 .sheet 修饰符的歧义)
    struct DietRoute: Identifiable {
        let id: UUID
        let editing: MealRecord?
        static var add: Self { Self(id: UUID(), editing: nil) }
        static func edit(_ meal: MealRecord) -> Self { Self(id: meal.id, editing: meal) }
    }

    @State private var mode = 0 // 0=记录 1=统计
    @State private var route: DietRoute?
    @State private var deleteError: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("模式", selection: $mode) {
                    Text("记录").tag(0)
                    Text("统计").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                if mode == 0 {
                    recordList
                } else {
                    DietStatsView(meals: meals)
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("饮食")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        route = .add
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                    }
                    .accessibilityLabel("添加饮食记录")
                }
            }
            .sheet(item: $route) { r in
                AddMealView(editing: r.editing)
            }
            .alert("删除失败", isPresented: Binding(get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(deleteError ?? "") }
        }
    }

    // MARK: 记录列表(按天分组)

    private var groupedByDay: [(day: Date, meals: [MealRecord])] {
        var result: [(Date, [MealRecord])] = []
        for meal in meals {
            let day = Calendar.current.startOfDay(for: meal.date)
            if result.last?.0 == day {
                result[result.count - 1].1.append(meal)
            } else {
                result.append((day, [meal]))
            }
        }
        return result.map { (day: $0.0, meals: $0.1) }
    }

    private var recordList: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                if meals.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "fork.knife.circle")
                            .font(.system(size: 44))
                            .foregroundStyle(.tertiary)
                        Text("还没有饮食记录")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button {
                            route = .add
                        } label: {
                            Label("拍下第一餐", systemImage: "camera")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.top, 110)
                }
                ForEach(groupedByDay, id: \.day) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(dayTitle(group.day))
                                .font(.subheadline.bold())
                            Spacer()
                            Text("\(group.meals.reduce(0) { $0 + $1.totalKcal }.kcalText) 千卡")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 4)
                        ForEach(group.meals) { meal in
                            Button {
                                route = .edit(meal)
                            } label: {
                                mealRow(meal)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(role: .destructive) {
                                    let photos = [meal.imageFileName, meal.afterImageFileName].compactMap { $0 }
                                    context.delete(meal)
                                    do {
                                        try context.save()
                                        for photo in photos { ImageStore.deleteAsync(photo) }
                                    } catch { context.rollback(); deleteError = error.localizedDescription }
                                } label: {
                                    Label("删除记录", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
            .padding(.bottom, 30)
        }
    }

    private func dayTitle(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "今天" }
        if Calendar.current.isDateInYesterday(day) { return "昨天" }
        return day.asShortDateString
    }

    private func mealRow(_ meal: MealRecord) -> some View {
        HStack(spacing: 12) {
            MealPhotoThumbnail(fileName: meal.imageFileName, fallbackIcon: meal.mealType.iconName)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(meal.mealType.displayName)
                        .font(.caption)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Theme.intake.opacity(0.12), in: Capsule())
                        .foregroundStyle(Theme.intake)
                    Text(meal.date.asTimeString)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Text(meal.items.isEmpty ? "待补充摄入" : meal.items.map(\.name).joined(separator: "、"))
                    .font(.subheadline)
                    .lineLimit(2)
                    .foregroundStyle(.primary)
                if !meal.diningPlace.isEmpty || meal.priceCents != nil {
                    Text([meal.diningPlace, meal.priceCents.map { "¥" + MealPrice.text($0) } ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if meal.usedPhotoComparison { Text("餐前餐后对比").font(.caption2).foregroundStyle(Theme.intake) }
                if !meal.note.isEmpty {
                    Text(meal.note)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            Text(meal.items.isEmpty ? "—" : meal.totalKcal.kcalText)
                .font(.headline.monospacedDigit())
            Text("千卡")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .cardStyle(padding: 12)
    }
}
