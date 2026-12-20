import Foundation
import Security

/// Datos compartidos entre la app, el widget y los Atajos (App Group + llavero con el mismo grupo).
enum SharedStore {
    static let appGroup = "group.com.gallebot.nutrilin"
    static var defaults = UserDefaults(suiteName: appGroup) ?? .standard
    static var container: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
            ?? URL.applicationSupportDirectory.appending(path: "Nutrilin", directoryHint: .isDirectory)
    }

    struct CachedSummary: Codable {
        var value: Summary
        var fetchedAt: Date
    }

    static func cachedSummary(_ period: Period, day: String = DayFormat.day(Date())) -> CachedSummary? {
        if period == .day {
            guard let data = defaults.data(forKey: "summary-day-\(day)") else { return nil }
            return try? JSONDecoder().decode(CachedSummary.self, from: data)
        }
        let prefix = "summary-\(period.rawValue)-"
        return defaults.dictionaryRepresentation().compactMap { key, value -> CachedSummary? in
            guard key.hasPrefix(prefix), let data = value as? Data,
                  let cached = try? JSONDecoder().decode(CachedSummary.self, from: data),
                  cached.value.start <= day, day <= cached.value.end else { return nil }
            return cached
        }.max { $0.fetchedAt < $1.fetchedAt }
    }

    static func save(summary: Summary, requestedDay: String? = nil, fetchedAt: Date = Date()) {
        let cached = CachedSummary(value: summary, fetchedAt: fetchedAt)
        if let data = try? JSONEncoder().encode(cached) {
            defaults.set(data, forKey: "summary-\(summary.period.rawValue)-\(requestedDay ?? summary.date)")
        }
        if summary.period == .day && summary.date == DayFormat.day(Date()) { save(Snapshot(summary: summary)) }
    }

    static func localDay(_ date: String = DayFormat.day(Date())) -> Summary {
        let state = (try? Outbox.read()) ?? Outbox.State()
        let cached = cachedSummary(.day, day: date)
        return LocalRecords.day(cached?.value, date: date, confirmed: state.confirmed, pending: state.ops,
                                health: state.confirmedHealth ?? [], cachedAt: cached?.fetchedAt, acknowledgedAt: state.acknowledgedAt ?? [:])
    }

    static func localSummary(_ period: Period, day date: String = DayFormat.day(Date())) -> Summary? {
        if period == .day { return localDay(date) }
        guard let cached = cachedSummary(period, day: date), let state = try? Outbox.read() else { return cachedSummary(period, day: date)?.value }
        let days = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("summary-day-") }.map { String($0.dropFirst("summary-day-".count)) }
        let inputDays = state.ops.compactMap { op -> String? in
            switch op.kind { case .create(let input), .update(let input, _): return input.date; default: return nil }
        }
        let dates = Set(days + inputDays + state.confirmed.map(\.date)).filter { $0 >= cached.value.start && $0 <= cached.value.end }
        var baseline: [Summary] = [], local: [Summary] = []
        for day in dates {
            let raw = cachedSummary(.day, day: day)
            let known = state.confirmed.filter { (state.acknowledgedAt?[$0.receiptKey] ?? state.acknowledgedAt?[$0.uid] ?? .distantPast) <= cached.fetchedAt }
            baseline.append(LocalRecords.day(raw?.value, date: day, confirmed: known, pending: [],
                                             cachedAt: raw?.fetchedAt, acknowledgedAt: state.acknowledgedAt ?? [:]))
            local.append(LocalRecords.day(raw?.value, date: day, confirmed: state.confirmed, pending: state.ops,
                                          cachedAt: raw?.fetchedAt, acknowledgedAt: state.acknowledgedAt ?? [:]))
        }
        return LocalRecords.period(cached.value, baseline: baseline, local: local)
    }

    static var localSnapshot: Snapshot { snapshot(for: DayFormat.day(Date())) }

    static func snapshot(for date: String) -> Snapshot {
        if let cached = cachedSummary(.day, day: date) {
            var snapshot = Snapshot(summary: localDay(date))
            snapshot.updatedAt = cached.fetchedAt
            return snapshot
        }
        // Una versión anterior guardaba sólo los totales del widget; se conservan hasta descargar el día completo.
        let stored = loadSnapshot()
        let raw = stored?.day == date ? stored : nil
        var snapshot = raw ?? .empty(date)
        let state = (try? Outbox.read()) ?? Outbox.State()
        let local = LocalRecords.day(nil, date: date, confirmed: state.confirmed, pending: state.ops,
                                     cachedAt: raw?.updatedAt, acknowledgedAt: state.acknowledgedAt ?? [:])
        snapshot.kcal += local.totals.kcal; snapshot.foodKcal += local.totals.foodKcal
        snapshot.alcoholKcal += local.totals.alcoholKcal; snapshot.drinks += local.totals.drinks
        snapshot.waterMl += local.totals.waterMl
        if let last = local.entries?.last(where: { $0.kind != .agua }) { snapshot.lastTitle = last.title }
        return snapshot
    }

    // MARK: Sesión en el llavero
    struct Credentials: Codable, Sendable { let server: String; let token: String }
    private static let service = "com.gallebot.nutrilin.session"

    private static func query(group: Bool) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service, kSecAttrAccount as String: "owner"]
        if group { q[kSecAttrAccessGroup as String] = appGroup }
        return q
    }

    static func loadCredentials() -> Credentials? {
        for group in [true, false] {  // sin firma (simulador) el grupo no existe: se usa el llavero propio
            var q = query(group: group)
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            if SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
               let creds = try? JSONDecoder().decode(Credentials.self, from: data) { return creds }
        }
        return nil
    }

    static func save(_ credentials: Credentials) throws {
        let data = try JSONEncoder().encode(credentials)
        // Disponible tras el primer desbloqueo: los Atajos y el widget también funcionan con el iPhone bloqueado.
        let attrs: [String: Any] = [kSecValueData as String: data,
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var lastStatus = errSecSuccess
        for group in [true, false] {
            let q = query(group: group)
            var status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
            if status == errSecItemNotFound { status = SecItemAdd(q.merging(attrs) { _, new in new } as CFDictionary, nil) }
            if status == errSecSuccess { return }
            lastStatus = status
        }
        throw APIError.server("No se pudo guardar la sesión en el llavero (\(lastStatus)).")
    }

    static func clearCredentials() {
        SecItemDelete(query(group: true) as CFDictionary)
        SecItemDelete(query(group: false) as CFDictionary)
    }

    static func client() -> APIClient? {
        guard let creds = loadCredentials(), let url = try? ServerAddress.parse(creds.server) else { return nil }
        return APIClient(baseURL: url, token: creds.token)
    }

    // MARK: Resumen para el widget
    struct Snapshot: Codable, Hashable, Sendable {
        var day: String
        var kcal: Int
        var foodKcal: Int
        var alcoholKcal: Int
        var drinks: Double
        var waterMl: Int
        var burnedKcal: Int?
        var steps: Int?
        var sleepMin: Int?
        var lastTitle: String?
        var updatedAt: Date

        static let placeholder = Snapshot(day: DayFormat.day(Date()), kcal: 1450, foodKcal: 1150, alcoholKcal: 300, drinks: 2,
                                          waterMl: 1500, burnedKcal: 2250, steps: 8400, sleepMin: 425,
                                          lastTitle: "Tacos de pastor", updatedAt: Date())
        static func empty(_ day: String = DayFormat.day(Date())) -> Snapshot {
            Snapshot(day: day, kcal: 0, foodKcal: 0, alcoholKcal: 0, drinks: 0, waterMl: 0, updatedAt: Date())
        }

        init(day: String, kcal: Int, foodKcal: Int, alcoholKcal: Int, drinks: Double, waterMl: Int, burnedKcal: Int? = nil,
             steps: Int? = nil, sleepMin: Int? = nil, lastTitle: String? = nil, updatedAt: Date) {
            self.day = day; self.kcal = kcal; self.foodKcal = foodKcal; self.alcoholKcal = alcoholKcal; self.drinks = drinks
            self.waterMl = waterMl; self.burnedKcal = burnedKcal; self.steps = steps; self.sleepMin = sleepMin
            self.lastTitle = lastTitle; self.updatedAt = updatedAt
        }

        init(summary s: Summary) {
            let last = s.entries?.last(where: { $0.kind != .agua })
            self.init(day: s.date, kcal: s.totals.kcal, foodKcal: s.totals.foodKcal, alcoholKcal: s.totals.alcoholKcal,
                      drinks: s.totals.drinks, waterMl: s.totals.waterMl, burnedKcal: s.health.burnedKcal, steps: s.health.steps,
                      sleepMin: s.health.sleepMin, lastTitle: last?.title, updatedAt: Date())
        }

        /// Si el resumen guardado es de otro día, el widget muestra ceros para hoy.
        var current: Snapshot { day == DayFormat.day(Date()) ? self : .empty() }
    }

    private static let snapshotKey = "widgetSnapshot"

    static func loadSnapshot() -> Snapshot? {
        guard let data = defaults.data(forKey: snapshotKey) else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }

    static func save(_ snapshot: Snapshot) {
        if let data = try? JSONEncoder().encode(snapshot) { defaults.set(data, forKey: snapshotKey) }
    }
}
