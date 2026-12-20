import Foundation
import HealthKit

/// Lee resúmenes diarios de Apple Salud (datos del iPhone y del Apple Watch) y escribe la nutrición registrada.
/// Cada registro se guarda con un identificador de sincronización propio, así editar o borrar en Nutrilin
/// reemplaza o quita la muestra correspondiente en Salud sin duplicarla.
final class HealthService: @unchecked Sendable {
    static let shared = HealthService()
    let store = HKHealthStore()

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private let energy = HKQuantityType(.dietaryEnergyConsumed)
    private let protein = HKQuantityType(.dietaryProtein)
    private let carbs = HKQuantityType(.dietaryCarbohydrates)
    private let fat = HKQuantityType(.dietaryFatTotal)
    private let alcohol = HKQuantityType(.numberOfAlcoholicBeverages)
    private let water = HKQuantityType(.dietaryWater)
    private let bodyMass = HKQuantityType(.bodyMass)

    private var shareTypes: Set<HKSampleType> { [energy, protein, carbs, fat, alcohol, water, bodyMass] }
    private var readTypes: Set<HKObjectType> {
        [HKQuantityType(.stepCount), HKQuantityType(.activeEnergyBurned), HKQuantityType(.basalEnergyBurned),
         HKQuantityType(.appleExerciseTime), HKQuantityType(.restingHeartRate), HKCategoryType(.sleepAnalysis),
         bodyMass, HKQuantityType(.height)]
    }

    /// iOS solo muestra la hoja de permisos la primera vez; después esta llamada no hace nada.
    func requestAuthorization() async throws {
        guard isAvailable else { throw APIError.validation("Apple Salud no está disponible en este dispositivo.") }
        try await store.requestAuthorization(toShare: shareTypes, read: readTypes)
    }

    // MARK: - Lectura: resúmenes diarios

    func days(from start: Date, to end: Date) async -> [HealthDay] {
        let calendar = Calendar.current
        let from = calendar.startOfDay(for: start)
        async let steps = daily(.stepCount, .cumulativeSum, .count(), from, end)
        async let active = daily(.activeEnergyBurned, .cumulativeSum, .kilocalorie(), from, end)
        async let basal = daily(.basalEnergyBurned, .cumulativeSum, .kilocalorie(), from, end)
        async let exercise = daily(.appleExerciseTime, .cumulativeSum, .minute(), from, end)
        async let resting = daily(.restingHeartRate, .discreteAverage, HKUnit.count().unitDivided(by: .minute()), from, end)
        async let weight = daily(.bodyMass, .mostRecent, .gramUnit(with: .kilo), from, end)
        async let sleepNights = sleep(from: from, to: end)
        let (s, a, b, e, r, w, sl) = await (steps, active, basal, exercise, resting, weight, sleepNights)

        var result: [HealthDay] = []
        var day = from
        while day <= end {
            let key = DayFormat.day(day)
            let night = sl[key]
            let item = HealthDay(date: key, steps: s[key].map { Int($0.rounded()) }, activeKcal: a[key].map { Int($0.rounded()) },
                                 basalKcal: b[key].map { Int($0.rounded()) }, exerciseMin: e[key].map { Int($0.rounded()) },
                                 sleepMin: night?.asleep, sleepDeepMin: night?.deep, sleepRemMin: night?.rem,
                                 sleepCoreMin: night?.core, awakeMin: night?.awake,
                                 restingHr: r[key].map { ($0 * 10).rounded() / 10 }, weightKg: w[key].map { ($0 * 10).rounded() / 10 })
            if item.steps != nil || item.activeKcal != nil || item.basalKcal != nil || item.sleepMin != nil || item.weightKg != nil {
                result.append(item)
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return result
    }

    private func daily(_ id: HKQuantityTypeIdentifier, _ options: HKStatisticsOptions, _ unit: HKUnit,
                       _ start: Date, _ end: Date) async -> [String: Double] {
        let type = HKQuantityType(id)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end)
        let descriptor = HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(type: type, predicate: predicate), options: options,
            anchorDate: Calendar.current.startOfDay(for: start), intervalComponents: DateComponents(day: 1))
        guard let collection = try? await descriptor.result(for: store) else { return [:] }
        var out: [String: Double] = [:]
        collection.enumerateStatistics(from: start, to: end) { stats, _ in
            let quantity: HKQuantity?
            if options.contains(.cumulativeSum) { quantity = stats.sumQuantity() }
            else if options.contains(.discreteAverage) { quantity = stats.averageQuantity() }
            else { quantity = stats.mostRecentQuantity() }
            if let quantity { out[DayFormat.day(stats.startDate)] = quantity.doubleValue(for: unit) }
        }
        return out
    }

    struct Night { var asleep = 0, deep = 0, rem = 0, core = 0, awake = 0 }

    /// Sueño por noche, asignado al día en que despiertas. Si el iPhone y el Watch registran la misma noche,
    /// se usa la fuente con más detalle (la que suma más sueño) para no contarlo dos veces.
    private func sleep(from start: Date, to end: Date) async -> [String: Night] {
        let predicate = HKQuery.predicateForSamples(withStart: start.addingTimeInterval(-12 * 3600), end: end)
        let descriptor = HKSampleQueryDescriptor(predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis), predicate: predicate)],
                                                 sortDescriptors: [SortDescriptor(\.startDate)])
        guard let samples = try? await descriptor.result(for: store) else { return [:] }
        var bySource: [String: [String: Night]] = [:]
        for sample in samples {
            let key = DayFormat.day(sample.endDate)
            guard key >= DayFormat.day(start) else { continue }
            let source = sample.sourceRevision.source.bundleIdentifier
            let minutes = Int((sample.endDate.timeIntervalSince(sample.startDate) / 60).rounded())
            var night = bySource[key, default: [:]][source, default: Night()]
            switch HKCategoryValueSleepAnalysis(rawValue: sample.value) {
            case .asleepDeep: night.deep += minutes; night.asleep += minutes
            case .asleepREM: night.rem += minutes; night.asleep += minutes
            case .asleepCore: night.core += minutes; night.asleep += minutes
            case .asleepUnspecified: night.asleep += minutes
            case .awake: night.awake += minutes
            default: break  // "en cama" no cuenta como sueño
            }
            bySource[key, default: [:]][source] = night
        }
        return bySource.compactMapValues { sources in
            sources.values.filter { $0.asleep > 0 }.max { $0.asleep < $1.asleep }
        }
    }

    func latestWeight() async -> Double? {
        let descriptor = HKSampleQueryDescriptor(predicates: [.quantitySample(type: bodyMass)],
                                                 sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)], limit: 1)
        return (try? await descriptor.result(for: store))?.first?.quantity.doubleValue(for: .gramUnit(with: .kilo))
    }

    // MARK: - Escritura

    func saveWeight(_ kg: Double, at date: Date = Date()) async throws {
        let sample = HKQuantitySample(type: bodyMass, quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: kg),
                                      start: date, end: date)
        try await store.save(sample)
    }

    private func syncID(_ uid: String, _ part: String) -> String { "nutrilin-\(uid)-\(part)" }

    private var parts: [(String, HKQuantityType)] {
        [("kcal", energy), ("protein", protein), ("carbs", carbs), ("fat", fat), ("alcohol", alcohol), ("water", water)]
    }

    /// Crea o reemplaza en Salud las muestras de un registro.
    func write(_ entry: Entry) async throws {
        if entry.deleted { return try await remove(uid: entry.uid) }
        let date = entry.moment
        var samples: [HKQuantitySample] = []
        var used: Set<String> = []
        func add(_ part: String, _ type: HKQuantityType, _ unit: HKUnit, _ value: Double?) {
            guard let value, value > 0 else { return }
            let metadata: [String: Any] = [HKMetadataKeySyncIdentifier: syncID(entry.uid, part),
                                           HKMetadataKeySyncVersion: NSNumber(value: entry.revision),
                                           HKMetadataKeyFoodType: entry.title]
            samples.append(HKQuantitySample(type: type, quantity: HKQuantity(unit: unit, doubleValue: value),
                                            start: date, end: date, metadata: metadata))
            used.insert(part)
        }
        switch entry.kind {
        case .agua:
            add("water", water, .literUnit(with: .milli), entry.waterMl.map(Double.init))
        case .alcohol, .comida:
            add("kcal", energy, .kilocalorie(), Double(entry.kcal))
            add("protein", protein, .gram(), entry.proteinG)
            add("carbs", carbs, .gram(), entry.carbsG)
            add("fat", fat, .gram(), entry.fatG)
            if entry.kind == .alcohol { add("alcohol", alcohol, .count(), entry.drinks) }
        }
        if !samples.isEmpty { try await store.save(samples) }
        // Si una edición quitó un dato (por ejemplo, la proteína), se borra su muestra anterior.
        if entry.revision > 1 {
            for (part, type) in parts where !used.contains(part) {
                try? await delete(type, ids: [syncID(entry.uid, part)])
            }
        }
    }

    func remove(uid: String) async throws {
        for (part, type) in parts { try? await delete(type, ids: [syncID(uid, part)]) }
    }

    private func delete(_ type: HKQuantityType, ids: [String]) async throws {
        let predicate = HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier, allowedValues: ids)
        _ = try await store.deleteObjects(of: type, predicate: predicate)
    }
}
