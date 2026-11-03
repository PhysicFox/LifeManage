import SwiftUI

// MARK: - 主题色

enum Theme {
    /// 苹果活动环三色
    static let move = Color(red: 0.980, green: 0.071, blue: 0.306)
    static let exercise = Color(red: 0.573, green: 0.910, blue: 0.165)
    static let stand = Color(red: 0.122, green: 0.878, blue: 0.827)

    /// 摄入(橙)与三大营养素
    static let intake = Color(red: 0.988, green: 0.620, blue: 0.039)
    static let protein = Color(red: 0.929, green: 0.263, blue: 0.353)
    static let carbs = Color(red: 0.980, green: 0.749, blue: 0.141)
    static let fat = Color(red: 0.447, green: 0.549, blue: 0.953)

    /// 热量缺口(绿)/盈余(红)
    static let deficitGood = Color(red: 0.220, green: 0.780, blue: 0.435)
    static let surplusBad = Color(red: 0.910, green: 0.290, blue: 0.290)

    /// 可选的日程颜色
    static let scheduleColors: [String] = [
        "#5B8DEF", "#F5A623", "#E5484D", "#30A46C",
        "#8E4EC6", "#00A2C7", "#E36D5D", "#8E8E93",
    ]
}

// MARK: - 卡片样式

extension View {
    func cardStyle(padding: CGFloat = 14) -> some View {
        self
            .padding(padding)
            .background(
                Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
    }
}

// MARK: - 颜色工具

extension Color {
    /// 支持 "#RRGGBB" / "RRGGBB"
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: .alphanumerics.inverted)
        var value: UInt64 = 0
        var r = 0.59, g = 0.56, b = 0.95
        if cleaned.count == 6, Scanner(string: cleaned).scanHexInt64(&value) {
            r = Double((value >> 16) & 0xFF) / 255.0
            g = Double((value >> 8) & 0xFF) / 255.0
            b = Double(value & 0xFF) / 255.0
        }
        self.init(red: r, green: g, blue: b)
    }
}

// MARK: - 进度环

struct RingView: View {
    let progress: Double // 0-1,可超过 1(环满并封顶)
    let color: Color
    var lineWidth: CGFloat = 10
    var size: CGFloat = 60

    var body: some View {
        ZStack {
            Circle()
                .stroke(color.opacity(0.18), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: CGFloat(min(max(progress, 0), 1)))
                .stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .foregroundColor(color)
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
        .animation(.easeInOut(duration: 0.4), value: progress)
    }
}

// MARK: - 小型指标块

struct MetricBadge: View {
    let title: String
    let value: String
    let unit: String
    let color: Color
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.title3.bold())
                    .monospacedDigit()
                Text(unit)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
