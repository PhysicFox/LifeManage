import SwiftUI
import SwiftData
import Charts

// MARK: - 饮食统计(日/周/月)

struct DietStatsView: View {
    let meals: [MealRecord]

    @State private var days = 7
    @AppStorage(PrefKeys.nutritionRevision) private var nutritionRevision = 0

    private var start: Date {
        Calendar.current.startOfDay(for: Date()).addingDays(-(days - 1))
    }

    private var periodMeals: [MealRecord] {
        meals.filter { $0.date >= start }
    }

    /// 每日摄入(补齐无记录的日子为 0)
    private var dailyIntake: [DayMetric] {
        let cal = Calendar.current
        var buckets: [Date: Double] = [:]
        for meal in periodMeals {
            let day = cal.startOfDay(for: meal.date)
            buckets[day, default: 0] += meal.totalKcal
        }
        return (0..<days).compactMap { offset in
            guard let day = cal.date(byAdding: .day, value: offset, to: start) else { return nil }
            return DayMetric(date: day, value: buckets[day] ?? 0)
        }
    }

    /// 每日三大营养素(克)
    private struct MacroDay: Identifiable {
        let id = UUID()
        let date: Date
        let protein: Double
        let carbs: Double
        let fat: Double
    }

    private var dailyMacros: [MacroDay] {
        let cal = Calendar.current
        var protein: [Date: Double] = [:]
        var carbs: [Date: Double] = [:]
        var fat: [Date: Double] = [:]
        for meal in periodMeals {
            let day = cal.startOfDay(for: meal.date)
            protein[day, default: 0] += meal.totalProtein
            carbs[day, default: 0] += meal.totalCarbs
            fat[day, default: 0] += meal.totalFat
        }
        return (0..<days).compactMap { offset in
            guard let day = cal.date(byAdding: .day, value: offset, to: start) else { return nil }
            return MacroDay(date: day, protein: protein[day] ?? 0, carbs: carbs[day] ?? 0, fat: fat[day] ?? 0)
        }
    }

    private var recordedDays: Int {
        Set(periodMeals.map { Calendar.current.startOfDay(for: $0.date) }).count
    }

    private var averageIntake: Double {
        let values = dailyIntake.filter { $0.value > 0 }.map(\.value)
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / Double(values.count)
    }

    /// 摄入目标(与营养引擎一致的简化值)
    private var targetKcal: Double {
        _ = nutritionRevision
        return NutritionEngine.summarize(meals: [], basalHK: nil, activeHK: nil).targetKcal
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Picker("范围", selection: $days) {
                    Text("近7天").tag(7)
                    Text("近30天").tag(30)
                    Text("近90天").tag(90)
                }
                .pickerStyle(.segmented)

                HStack(spacing: 10) {
                    MetricBadge(title: "平均每日摄入", value: averageIntake.kcalText, unit: "千卡", color: Theme.intake, icon: "flame.fill")
                    MetricBadge(title: "记录天数", value: "\(recordedDays)", unit: "天", color: .accentColor, icon: "calendar")
                    MetricBadge(title: "记录餐数", value: "\(periodMeals.count)", unit: "餐", color: Theme.protein, icon: "fork.knife")
                }

                NavigationLink { EnergyHistoryView() } label: { Label("热量缺口历史", systemImage: "chart.bar.xaxis") }.cardStyle()
                intakeChartCard
                macroChartCard
                macroPieCard
            }
            .padding(16)
            .padding(.bottom, 30)
        }
    }

    private var intakeChartCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("每日摄入热量", systemImage: "flame.fill")
                .font(.headline)
            Chart {
                ForEach(dailyIntake) { metric in
                    BarMark(
                        x: .value("日期", metric.date, unit: .day),
                        y: .value("千卡", metric.value)
                    )
                    .foregroundStyle(Theme.intake.gradient)
                }
                RuleMark(y: .value("目标", targetKcal))
                    .foregroundStyle(Theme.deficitGood)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .annotation(position: .top, alignment: .trailing) {
                        Text("目标 \(targetKcal.kcalText)")
                            .font(.caption2)
                            .foregroundStyle(Theme.deficitGood)
                    }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: days > 7 ? 6 : 7)) { _ in
                    AxisValueLabel(format: .dateTime.month(.defaultDigits).day())
                }
            }
            .frame(height: 200)
        }
        .cardStyle()
    }

    private var macroChartCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("三大营养素(克/天)", systemImage: "chart.bar.fill")
                .font(.headline)
            Chart(dailyMacros) { day in
                BarMark(
                    x: .value("日期", day.date, unit: .day),
                    y: .value("克", day.protein)
                )
                .foregroundStyle(by: .value("营养素", "蛋白"))
                BarMark(
                    x: .value("日期", day.date, unit: .day),
                    y: .value("克", day.carbs)
                )
                .foregroundStyle(by: .value("营养素", "碳水"))
                BarMark(
                    x: .value("日期", day.date, unit: .day),
                    y: .value("克", day.fat)
                )
                .foregroundStyle(by: .value("营养素", "脂肪"))
            }
            .chartForegroundStyleScale([
                "蛋白": Theme.protein,
                "碳水": Theme.carbs,
                "脂肪": Theme.fat,
            ])
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: days > 7 ? 6 : 7)) { _ in
                    AxisValueLabel(format: .dateTime.month(.defaultDigits).day())
                }
            }
            .frame(height: 200)
            legend
        }
        .cardStyle()
    }

    private var macroPieCard: some View {
        let totalProtein = periodMeals.reduce(0) { $0 + $1.totalProtein }
        let totalCarbs = periodMeals.reduce(0) { $0 + $1.totalCarbs }
        let totalFat = periodMeals.reduce(0) { $0 + $1.totalFat }
        let hasData = totalProtein + totalCarbs + totalFat > 0
        return VStack(alignment: .leading, spacing: 10) {
            Label("营养素占比(近 \(days) 天合计)", systemImage: "chart.pie.fill")
                .font(.headline)
            if hasData {
                Chart {
                    SectorMark(angle: .value("蛋白", totalProtein), innerRadius: .ratio(0.55))
                        .foregroundStyle(by: .value("营养素", "蛋白"))
                    SectorMark(angle: .value("碳水", totalCarbs), innerRadius: .ratio(0.55))
                        .foregroundStyle(by: .value("营养素", "碳水"))
                    SectorMark(angle: .value("脂肪", totalFat), innerRadius: .ratio(0.55))
                        .foregroundStyle(by: .value("营养素", "脂肪"))
                }
                .chartForegroundStyleScale([
                    "蛋白": Theme.protein,
                    "碳水": Theme.carbs,
                    "脂肪": Theme.fat,
                ])
                .frame(height: 190)
            } else {
                Text("该时段暂无记录")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            }
            legend
        }
        .cardStyle()
    }

    private var legend: some View {
        HStack(spacing: 16) {
            legendDot(Theme.protein, "蛋白")
            legendDot(Theme.carbs, "碳水")
            legendDot(Theme.fat, "脂肪")
            Spacer()
        }
        .font(.caption)
    }

    private func legendDot(_ color: Color, _ name: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(name)
        }
    }
}
