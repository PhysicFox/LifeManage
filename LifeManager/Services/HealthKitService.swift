import Foundation
import HealthKit

// MARK: - 数据结构

struct DayMetric: Identifiable {
    let id: UUID
    let date: Date
    let value: Double
    var hasSamples: Bool = true

    init(id: UUID = UUID(), date: Date, value: Double, hasSamples: Bool = true) {
        self.id = id
        self.date = date
        self.value = value
        self.hasSamples = hasSamples
    }
}

/// 一天的活动圆环数据
struct ActivityDay: Identifiable {
    let id: UUID
    let date: Date
    var activeKcal: Double = 0
    var exerciseMinutes: Double = 0
    var standHours: Double = 0
    var moveGoalKcal: Double = 0
    var exerciseGoalMinutes: Double = 0
    var standGoalHours: Double = 0

    init(id: UUID = UUID(), date: Date) {
        self.id = id
        self.date = date
    }
}

/// 一次锻炼
struct WorkoutItem: Identifiable {
    let id: UUID
    let name: String
    let start: Date
    let durationMinutes: Double
    let kcal: Double
    let distanceKm: Double?
    var end: Date = Date()
    var source: String = ""
    var device: String? = nil
    var indoor: Bool? = nil
    var elevationMeters: Double? = nil
    var activityType: HKWorkoutActivityType = .other

    var paceText: String? {
        guard [.running, .walking, .hiking].contains(activityType), let distanceKm, distanceKm > 0 else { return nil }
        let seconds = Int((durationMinutes * 60 / distanceKm).rounded())
        return "\(seconds / 60)′\(String(format: "%02d", seconds % 60))″ / 公里"
    }
}

// MARK: - 服务

/// 只读运动、活动环与热量计算所需能量，不读取身体监测指标。
final class HealthKitService: ObservableObject {
    static let shared = HealthKitService()

    @Published var isAuthorized = false
    @Published var lastError: String?

    private let store = HKHealthStore()
    private let cal = Calendar.current

    private init() {}

    static var isHealthAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    // MARK: 权限

    static var readTypes: Set<HKObjectType> {
        var types: Set<HKObjectType> = []
        let quantityIDs: [HKQuantityTypeIdentifier] = [
            .activeEnergyBurned, .basalEnergyBurned, .appleExerciseTime,
            .stepCount, .distanceWalkingRunning, .distanceCycling,
        ]
        for id in quantityIDs {
            if let t = HKObjectType.quantityType(forIdentifier: id) { types.insert(t) }
        }
        types.insert(HKObjectType.workoutType())
        types.insert(HKObjectType.activitySummaryType())
        return types
    }

    /// 日常使用不向健康 App 写数据。
    static var shareTypes: Set<HKSampleType> { [] }

    private var authorizationTask: Task<Void, Never>?
    @MainActor
    func requestAuthorization(force: Bool = false) async {
        if let authorizationTask { await authorizationTask.value; return }
        guard Self.isHealthAvailable else { lastError = "此设备不支持健康数据"; return }
        let task = Task { @MainActor in
            do {
                let status: HKAuthorizationRequestStatus = try await withCheckedThrowingContinuation { continuation in
                    store.getRequestStatusForAuthorization(toShare: Self.shareTypes, read: Self.readTypes) { status, error in
                        if let error { continuation.resume(throwing: error) }
                        else { continuation.resume(returning: status) }
                    }
                }
                if force || status != .unnecessary {
                    try await store.requestAuthorization(toShare: Self.shareTypes, read: Self.readTypes)
                }
                // HealthKit 不公开读取授权细节；这里只表示已完成请求流程。
                isAuthorized = true; lastError = nil
                NotificationCenter.default.post(name: .workoutsShouldRefresh, object: nil)
            } catch { lastError = error.localizedDescription }
        }
        authorizationTask = task
        await task.value
        authorizationTask = nil
    }

    // MARK: 每日累计量(步数/能量/时长)

    /// 按天聚合某类累计量
    func dailySum(type: HKQuantityTypeIdentifier, unit: HKUnit, from: Date, to: Date) async throws -> [DayMetric] {
        guard let quantityType = HKQuantityType.quantityType(forIdentifier: type) else { return [] }
        let start = cal.startOfDay(for: from)
        let end = cal.startOfDay(for: to)
        let query = HKStatisticsCollectionQuery(
            quantityType: quantityType,
            quantitySamplePredicate: nil,
            options: .cumulativeSum,
            anchorDate: start,
            intervalComponents: DateComponents(day: 1)
        )
        return try await withCheckedThrowingContinuation { cont in
            let gate = ContinuationGate()
            let store = self.store
            query.initialResultsHandler = { _, collection, error in
                guard gate.tryResume() else { return }
                if let error { cont.resume(throwing: error); return }
                var result: [DayMetric] = []
                collection?.enumerateStatistics(from: start, to: end) { statistics, _ in
                    let value = statistics.sumQuantity()?.doubleValue(for: unit) ?? 0
                    result.append(DayMetric(date: statistics.startDate, value: value, hasSamples: statistics.sumQuantity() != nil))
                }
                cont.resume(returning: result)
            }
            store.execute(query)
        }
    }

    static func activitySummaryComponents(from: Date, to: Date, calendar: Calendar = .current) -> (start: DateComponents, end: DateComponents) {
        var startComps = calendar.dateComponents([.year, .month, .day], from: calendar.startOfDay(for: from))
        var endComps = calendar.dateComponents([.year, .month, .day], from: to)
        startComps.calendar = calendar
        endComps.calendar = calendar
        return (startComps, endComps)
    }

    func activitySummaries(from: Date, to: Date) async throws -> [ActivityDay] {
        let comps = Self.activitySummaryComponents(from: from, to: to, calendar: cal)
        let predicate = HKQuery.predicate(forActivitySummariesBetweenStart: comps.start, end: comps.end)
        return try await withCheckedThrowingContinuation { cont in
            let gate = ContinuationGate()
            let cal = self.cal
            let store = self.store
            let query = HKActivitySummaryQuery(predicate: predicate) { _, summaries, error in
                guard gate.tryResume() else { return }
                if let error { cont.resume(throwing: error); return }
                var result: [ActivityDay] = []
                for summary in (summaries ?? []) {
                    let comps = summary.dateComponents(for: cal)
                    guard let date = cal.date(from: comps) else { continue }
                    var day = ActivityDay(id: UUID(), date: date)
                    day.activeKcal = summary.activeEnergyBurned.doubleValue(for: .kilocalorie())
                    day.moveGoalKcal = summary.activeEnergyBurnedGoal.doubleValue(for: .kilocalorie())
                    day.exerciseMinutes = summary.appleExerciseTime.doubleValue(for: .second()) / 60
                    day.exerciseGoalMinutes = summary.appleExerciseTimeGoal.doubleValue(for: .second()) / 60
                    day.standHours = summary.appleStandHours.doubleValue(for: .count())
                    day.standGoalHours = summary.appleStandHoursGoal.doubleValue(for: .count())
                    result.append(day)
                }
                cont.resume(returning: result.sorted { $0.date < $1.date })
            }
            store.execute(query)
        }
    }


    // MARK: 锻炼记录

    func workouts(from: Date, to: Date) async throws -> [WorkoutItem] {
        let predicate = HKQuery.predicateForSamples(withStart: from, end: to, options: .strictStartDate)
        return try await withCheckedThrowingContinuation { cont in
            let query = HKSampleQuery(
                sampleType: HKObjectType.workoutType(),
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)]
            ) { _, samples, error in
                if let error { cont.resume(throwing: error); return }
                let items: [WorkoutItem] = ((samples as? [HKWorkout]) ?? []).map { workout in
                    WorkoutItem(
                        id: workout.uuid,
                        name: Self.workoutName(workout.workoutActivityType),
                        start: workout.startDate,
                        durationMinutes: workout.duration / 60,
                        kcal: workout.totalEnergyBurned?.doubleValue(for: .kilocalorie()) ?? 0,
                        distanceKm: workout.totalDistance?.doubleValue(for: HKUnit(from: "km")),
                        end: workout.endDate,
                        source: workout.sourceRevision.source.name,
                        device: workout.device?.model,
                        indoor: workout.metadata?[HKMetadataKeyIndoorWorkout] as? Bool,
                        elevationMeters: (workout.metadata?[HKMetadataKeyElevationAscended] as? HKQuantity)?.doubleValue(for: .meter()),
                        activityType: workout.workoutActivityType
                    )
                }
                cont.resume(returning: items.filter { $0.start >= from && $0.start < to })
            }
            store.execute(query)
        }
    }

    static func workoutName(_ type: HKWorkoutActivityType) -> String {
        switch type {
        case .running: return "跑步"
        case .walking: return "步行"
        case .cycling: return "骑行"
        case .swimming: return "游泳"
        case .functionalStrengthTraining, .traditionalStrengthTraining: return "力量训练"
        case .coreTraining: return "核心训练"
        case .highIntensityIntervalTraining: return "HIIT"
        case .yoga: return "瑜伽"
        case .pilates: return "普拉提"
        case .hiking: return "徒步"
        case .elliptical: return "椭圆机"
        case .rowing: return "划船机"
        case .stairClimbing: return "爬楼梯"
        case .dance: return "舞蹈"
        case .badminton: return "羽毛球"
        case .basketball: return "篮球"
        case .soccer: return "足球"
        case .tennis: return "网球"
        case .tableTennis: return "乒乓球"
        case .volleyball: return "排球"
        case .jumpRope: return "跳绳"
        case .climbing: return "攀岩"
        case .flexibility: return "拉伸"
        case .skatingSports: return "滑冰"
        case .snowSports: return "滑雪"
        case .martialArts: return "武术"
        case .boxing: return "拳击"
        default: return "运动"
        }
    }

}
