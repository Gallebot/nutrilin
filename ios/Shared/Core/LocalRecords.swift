import Foundation

extension EntryInput {
    var localEntry: Entry {
        Entry(uid: uid, kind: kind, meal: meal ?? (kind == .comida ? .forTime(DayFormat.date(day: date, time: time) ?? Date()) : nil),
              title: title, description: description, date: date, time: time, kcal: kcal ?? 0,
              proteinG: proteinG, carbsG: carbsG, fatG: fatG, drinks: drinks, waterMl: waterMl,
              items: items, source: source, confidence: confidence, aiModel: aiModel, revision: 0,
              changeSeq: 0, deleted: false, photoId: photoId)
    }
}

/// El snapshot sigue siendo del servidor; esta proyección se calcula al leer, nunca se vuelve a guardar como snapshot.
enum LocalRecords {
    /// Aplica solamente la diferencia local de cada día al resumen descargado del periodo.
    static func period(_ cached: Summary, baseline: [Summary], local: [Summary]) -> Summary {
        var result = cached
        for day in local where day.date >= cached.start && day.date <= cached.end {
            let old = baseline.first { $0.date == day.date } ?? empty(day.date)
            guard old.totals != day.totals || old.byMeal != day.byMeal else { continue }
            result.totals.adjust(from: old.totals, to: day.totals)
            result.loggedDays += day.loggedDays - old.loggedDays
            if day.alcoholDays != old.alcoholDays {
                result.alcoholDates.removeAll { $0 == day.date }
                if day.alcoholDays > 0 { result.alcoholDates.append(day.date) }
            }
            for meal in Meal.allCases {
                result.byMeal[meal.rawValue, default: 0] += (day.byMeal[meal.rawValue] ?? 0) - (old.byMeal[meal.rawValue] ?? 0)
            }
            let index = result.series.firstIndex {
                cached.period == .year ? $0.date.prefix(7) == day.date.prefix(7) : $0.date == day.date
            }
            if let i = index {
                result.series[i].kcal += day.totals.kcal - old.totals.kcal
                result.series[i].foodKcal = (result.series[i].foodKcal ?? 0) + day.totals.foodKcal - old.totals.foodKcal
                result.series[i].alcoholKcal = (result.series[i].alcoholKcal ?? 0) + day.totals.alcoholKcal - old.totals.alcoholKcal
                result.series[i].drinks += day.totals.drinks - old.totals.drinks
                result.series[i].waterMl += day.totals.waterMl - old.totals.waterMl
                if cached.period != .year { result.series[i].logged = day.loggedDays > 0 }
            }
        }
        result.alcoholDates = Array(Set(result.alcoholDates)).sorted()
        result.alcoholDays = result.alcoholDates.count
        result.averages.kcal = result.loggedDays > 0 ? result.totals.kcal / result.loggedDays : nil
        return result
    }

    static func day(_ cached: Summary?, date: String, confirmed: [Entry], pending: [PendingOp],
                    health: [HealthDay] = [], cachedAt: Date? = nil, acknowledgedAt: [String: Date] = [:]) -> Summary {
        var result = cached?.date == date ? cached! : empty(date)
        var entries = result.entries ?? []
        for entry in confirmed.sorted(by: { $0.revision < $1.revision }) {
            if let cachedAt, let acknowledged = acknowledgedAt[entry.receiptKey] ?? acknowledgedAt[entry.uid], acknowledged <= cachedAt { continue }
            if let old = entries.first(where: { $0.uid == entry.uid }), old.revision >= entry.revision { continue }
            entries.removeAll { $0.uid == entry.uid }
            if entry.date == date && !entry.deleted { entries.append(entry) }
        }
        if let localHealth = health.first(where: { $0.date == date }),
           (acknowledgedAt["health:" + date] ?? .distantFuture) > (cachedAt ?? .distantPast),
           let weight = localHealth.weightKg { result.health.weightKg = weight }
        for op in pending {
            switch op.kind {
            case .health(let days):
                if let weight = days.first(where: { $0.date == date })?.weightKg { result.health.weightKg = weight }
            case .create(let input), .update(let input, _):
                guard input.kcal != nil || input.kind == .agua else { continue }
                let previous = entries.first { $0.uid == input.uid }
                entries.removeAll { $0.uid == input.uid }
                if input.date == date {
                    var local = input.localEntry
                    if case .update(_, let revision) = op.kind { local.revision = max(revision, previous?.revision ?? 0) }
                    entries.append(local)
                }
            case .delete(let uid, _, _): entries.removeAll { $0.uid == uid }
            default: break
            }
        }
        result.entries = entries.sorted { ($0.time, $0.uid) < ($1.time, $1.uid) }
        result.totals = totals(entries)
        result.byMeal = Dictionary(grouping: entries.filter { $0.kind == .comida }, by: { $0.meal?.rawValue ?? Meal.comida.rawValue })
            .mapValues { $0.reduce(0) { $0 + $1.kcal } }
        result.health.balanceKcal = result.health.burnedKcal.map { result.totals.kcal - $0 }
        result.loggedDays = entries.contains { $0.kind == .comida } ? 1 : 0
        result.alcoholDays = entries.contains { $0.kind == .alcohol } ? 1 : 0
        result.alcoholDates = result.alcoholDays == 0 ? [] : [date]
        return result
    }

    static func totals(_ entries: [Entry]) -> Totals {
        Totals(kcal: entries.reduce(0) { $0 + $1.kcal },
               foodKcal: entries.filter { $0.kind == .comida }.reduce(0) { $0 + $1.kcal },
               alcoholKcal: entries.filter { $0.kind == .alcohol }.reduce(0) { $0 + $1.kcal },
               proteinG: entries.reduce(0) { $0 + ($1.proteinG ?? 0) },
               carbsG: entries.reduce(0) { $0 + ($1.carbsG ?? 0) }, fatG: entries.reduce(0) { $0 + ($1.fatG ?? 0) },
               drinks: entries.reduce(0) { $0 + ($1.drinks ?? 0) }, waterMl: entries.reduce(0) { $0 + ($1.waterMl ?? 0) }, entries: entries.count)
    }

    static func empty(_ date: String) -> Summary {
        Summary(period: .day, date: date, start: date, end: date, label: DayFormat.pretty(date), prev: date, next: date,
                totals: totals([]), averages: Averages(), loggedDays: 0, daysInPeriod: 1, alcoholDays: 0, alcoholDates: [],
                byMeal: [:], drinksByType: [], topFoods: [], health: HealthSummary(), series: [], entries: [])
    }
}

extension Totals {
    mutating func adjust(from old: Totals, to new: Totals) {
        kcal += new.kcal - old.kcal; foodKcal += new.foodKcal - old.foodKcal; alcoholKcal += new.alcoholKcal - old.alcoholKcal
        proteinG += new.proteinG - old.proteinG; carbsG += new.carbsG - old.carbsG; fatG += new.fatG - old.fatG
        drinks += new.drinks - old.drinks; waterMl += new.waterMl - old.waterMl; entries += new.entries - old.entries
    }
}
