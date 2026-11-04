import Foundation

/// 一天的营养汇总
struct NutritionSummary {
    var intakeKcal: Double = 0    // 摄入
    var protein: Double = 0
    var carbs: Double = 0
    var fat: Double = 0
    var basalKcal: Double = 0     // 基础代谢(Watch 静息能量或公式估算)
    var activeKcal: Double = 0    // 活动消耗
    var totalBurnKcal: Double = 0 // 总消耗
    var balanceKcal: Double = 0   // 摄入-消耗,负数=缺口,正数=盈余
    var targetKcal: Double = 0    // 建议摄入目标
    var isEstimated: Bool = false // 消耗是否含公式估算成分

    var basalEstimated = false
    var activeEstimated = false
    var basalMeasured = false
    var proteinTarget: Double = 0
    var carbsTarget: Double = 0
    var fatTarget: Double = 0

    var balanceIsDeficit: Bool { balanceKcal < 0 }
}

/// 营养计算引擎
enum NutritionEngine {

    /// Mifflin-St Jeor 公式估算基础代谢
    static func bmrByFormula(sex: UserSex, age: Int, heightCm: Double, weightKg: Double) -> Double {
        guard age > 0, heightCm > 0, weightKg > 0 else { return 0 }
        let base = 10 * weightKg + 6.25 * heightCm - 5 * Double(age)
        switch sex {
        case .male: return base + 5
        case .female: return base - 161
        case .other: return base - 78
        }
    }

    static var currentBMRFormula: Double {
        let ud = UserDefaults.standard
        let sex = UserSex(rawValue: (ud.object(forKey: PrefKeys.sex) as? Int) ?? UserSex.other.rawValue) ?? .other
        let birthYear = (ud.object(forKey: PrefKeys.birthYear) as? Int) ?? 2000
        let age = birthYear > 1900 ? Calendar.current.component(.year, from: Date()) - birthYear : 0
        return bmrByFormula(sex: sex, age: age,
                            heightCm: (ud.object(forKey: PrefKeys.heightCm) as? Double) ?? 170,
                            weightKg: (ud.object(forKey: PrefKeys.weightKg) as? Double) ?? 60)
    }

    /// 活动消耗的兜底:BMR × (活动系数-1)
    static var fallbackActive: Double {
        let level = ActivityLevel(rawValue: (UserDefaults.standard.object(forKey: PrefKeys.activityLevel) as? Int) ?? ActivityLevel.light.rawValue) ?? .light
        return referenceBMR * (level.factor - 1)
    }

    static var referenceBMR: Double {
        let ud = UserDefaults.standard
        let measured = ud.double(forKey: PrefKeys.measuredBMR)
        return ud.integer(forKey: PrefKeys.bmrSource) == 2 && measured.isFinite && measured > 0
            ? measured : currentBMRFormula
    }

    struct MacroTargets {
        var protein: Double
        var carbs: Double
        var fat: Double
        var kcal: Double { protein * 4 + carbs * 4 + fat * 9 }
    }

    static func macroTargets(for targetKcal: Double) -> MacroTargets {
        let target = max(targetKcal, 0)
        let automatic = MacroTargets(protein: target * 0.25 / 4, carbs: target * 0.50 / 4, fat: target * 0.25 / 9)
        let ud = UserDefaults.standard
        guard ud.bool(forKey: PrefKeys.customMacrosEnabled) else { return automatic }
        func value(_ key: String, fallback: Double) -> Double {
            guard let number = ud.object(forKey: key) as? Double, number.isFinite, number >= 0 else { return fallback }
            return number
        }
        return MacroTargets(protein: value(PrefKeys.proteinTarget, fallback: automatic.protein),
                            carbs: value(PrefKeys.carbsTarget, fallback: automatic.carbs),
                            fat: value(PrefKeys.fatTarget, fallback: automatic.fat))
    }

    /// 汇总某天的营养数据
    /// - Parameters:
    ///   - meals: 当天的饮食记录
    ///   - basalHK: 当天 HealthKit 静息能量(kcal),可能为 nil(没戴表)
    ///   - activeHK: 当天活动能量(kcal),可能为 nil
    /// - Parameters:
    ///   - dayProgress: 当天已过比例(0-1)。nil 表示完整一天(历史日/目标计算),估算值不折算;
    ///     传入当天已过比例时,BMR/活动"全天估算"按比例折算,避免凌晨把全天预估当作当日实际消耗。
    ///     HealthKit 实测值(当天真实累计)不折算。
    static func summarize(meals: [MealRecord], basalHK: Double?, activeHK: Double?, dayProgress: Double? = nil) -> NutritionSummary {
        var s = NutritionSummary()
        s.intakeKcal = meals.reduce(0) { $0 + $1.totalKcal }
        s.protein = meals.reduce(0) { $0 + $1.totalProtein }
        s.carbs = meals.reduce(0) { $0 + $1.totalCarbs }
        s.fat = meals.reduce(0) { $0 + $1.totalFat }
        func prorate(_ value: Double) -> Double {
            guard let p = dayProgress else { return value }
            return value * min(max(p, 0), 1)
        }

        let ud = UserDefaults.standard
        let source = ud.integer(forKey: PrefKeys.bmrSource)
        let measured = ud.double(forKey: PrefKeys.measuredBMR)

        // 基础代谢:优先 Watch 静息能量,无数据或用户选择公式时用公式(全天估算按当日已过比例折算)
        if source == 2 && measured.isFinite && measured > 0 {
            s.basalKcal = prorate(measured)
            s.basalMeasured = true
        } else if source == 0, let basal = basalHK, basal > 0 {
            s.basalKcal = basal
        } else {
            s.basalKcal = prorate(currentBMRFormula)
            s.basalEstimated = true
            s.isEstimated = true
        }

        // 活动消耗:优先 Watch 活动能量,无数据时按活动水平兜底(全天估算按当日已过比例折算)
        if let active = activeHK, active >= 0 {
            s.activeKcal = active
        } else {
            s.activeKcal = prorate(fallbackActive)
            s.activeEstimated = true
            s.isEstimated = true
        }

        s.totalBurnKcal = s.basalKcal + s.activeKcal
        s.balanceKcal = s.intakeKcal - s.totalBurnKcal

        // 建议摄入目标
        let goal = NutritionGoal(rawValue: ud.integer(forKey: PrefKeys.goal)) ?? .maintain
        var target: Double
        switch goal {
        case .lose: target = s.totalBurnKcal - 500
        case .maintain: target = s.totalBurnKcal
        case .gain: target = s.totalBurnKcal + 300
        }
        if ud.bool(forKey: PrefKeys.customTargetEnabled) {
            let custom = ud.double(forKey: PrefKeys.customTargetKcal)
            if custom > 0 { target = custom }
        }
        s.targetKcal = max(target, 1200) // 自动目标下限保持原行为
        let macros = macroTargets(for: s.targetKcal)
        s.proteinTarget = macros.protein
        s.carbsTarget = macros.carbs
        s.fatTarget = macros.fat
        return s
    }
}
