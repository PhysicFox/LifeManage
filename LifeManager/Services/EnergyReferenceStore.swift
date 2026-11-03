import Foundation
import SwiftData

@MainActor
enum EnergyReferenceStore {
    static func capture(context: ModelContext, now: Date = Date()) throws {
        let reference = EnergyReference.current
        guard reference.formulaBMR.isFinite, reference.formulaBMR > 0 else { return }
        var descriptor = FetchDescriptor<EnergySettingsRecord>(sortBy: [SortDescriptor(\.effectiveAt, order: .reverse)])
        descriptor.fetchLimit = 1
        if let latest = try context.fetch(descriptor).first, latest.reference == reference { return }
        let record = EnergySettingsRecord(); record.effectiveAt = now
        record.bmrSource = reference.source; record.formulaBMR = reference.formulaBMR
        record.measuredBMR = reference.measuredBMR; record.measuredAt = reference.measuredAt; record.activityFactor = reference.activityFactor
        context.insert(record)
        do { try context.save() } catch { context.rollback(); throw error }
    }
}
