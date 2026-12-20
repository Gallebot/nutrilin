import Foundation
import Network
import SwiftUI
import UIKit

@MainActor
final class AppState: ObservableObject {
    @Published var isLoggedIn = false
    @Published var day = DayFormat.day(Date())
    @Published var today: Summary?
    @Published var frequent: [FrequentItem] = []
    @Published var status: ServerStatus?
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var loginMessage: String?
    @Published var showLog = false
    @Published var openCamera = false
    /// Abrir la estimación pendiente con el teclado listo para responder a Gemini (desde la Live Activity).
    @Published var focusAnswer = false
    @Published var reviewEstimate = false
    @Published var lastSync: Date?
    @Published var syncMessage: String?
    @Published var isSyncing = false
    @Published var serverReachable = false
    @Published var needsLogin = SharedStore.defaults.bool(forKey: "needsLogin")
    @Published var showLogin = false
    /// Guardado localmente; espera confirmación del servidor.
    @Published var pending: [PendingOp] = []
    @Published var isSendingPending = false
    private(set) var client: APIClient?
    private let monitor = NWPathMonitor()
    private var queueObserver: NSObjectProtocol?

    var server: String { client?.baseURL.absoluteString ?? ServerAddress.suggested }
    var isToday: Bool { day == DayFormat.day(Date()) }

    private let healthKey = "healthSyncedDay"
    private let cacheKey = "todayCache"
    private struct Cache: Codable { var today: Summary; var frequent: [FrequentItem] }
    private let healthAskedKey = "healthAuthorizationAsked"

    init(monitorNetwork: Bool = true) {
        if let creds = SharedStore.loadCredentials(), let url = try? ServerAddress.parse(creds.server) {
            client = APIClient(baseURL: url, token: creds.token)
            isLoggedIn = true
        }
        lastSync = SharedStore.defaults.object(forKey: "lastSync") as? Date
        if let data = SharedStore.defaults.data(forKey: cacheKey), let cached = try? JSONDecoder().decode(Cache.self, from: data) {
            frequent = cached.frequent
            if SharedStore.cachedSummary(.day, day: cached.today.date) == nil {
                SharedStore.save(summary: cached.today, fetchedAt: lastSync ?? .distantPast)
            }
        }
        reloadLocal()
        queueObserver = NotificationCenter.default.addObserver(forName: Outbox.changed, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.reloadLocal()
                if UIApplication.shared.applicationState == .background { BackgroundSync.schedule() }
                else if self.isLoggedIn { await self.sync() }
            }
        }
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isLoggedIn else { return }
                await self.sync()
            }
        }
        if monitorNetwork { monitor.start(queue: DispatchQueue(label: "nutrilin.network")) }
        #if DEBUG
        // Solo para pruebas en el simulador: SIMCTL_CHILD_NUTRILIN_DEBUG_SERVER / _PASSWORD al lanzar.
        let env = ProcessInfo.processInfo.environment
        if !isLoggedIn, let server = env["NUTRILIN_DEBUG_SERVER"], let password = env["NUTRILIN_DEBUG_PASSWORD"] {
            Task { try? await login(server: server, password: password) }
        }
        #endif
    }

    deinit {
        monitor.cancel()
        if let queueObserver { NotificationCenter.default.removeObserver(queueObserver) }
    }

    // MARK: Sesión

    func login(server: String, password: String) async throws {
        let url = try ServerAddress.parse(server)
        let result = try await APIClient(baseURL: url).login(password: password, deviceName: UIDevice.current.name)
        try SharedStore.save(.init(server: url.absoluteString, token: result.token))
        client = APIClient(baseURL: url, token: result.token)
        loginMessage = nil
        needsLogin = false; showLogin = false
        SharedStore.defaults.set(false, forKey: "needsLogin")
        isLoggedIn = true
        await refresh()
        await sync()
    }

    func logout() async {
        do { try await client?.logout(); loginMessage = nil }
        catch { loginMessage = "Sesión cerrada en este iPhone. El servidor no respondió; el acceso vencerá solo en 30 días." }
        clearSession()
    }

    private func clearSession() {
        SharedStore.clearCredentials()
        client = nil
        isLoggedIn = false
        status = nil; errorMessage = nil
        needsLogin = false; showLogin = false
        SharedStore.defaults.set(false, forKey: "needsLogin")  // los registros locales y la cola se conservan
    }

    func report(_ error: Error) {
        if error is CancellationError { return }
        if let apiError = error as? APIError, apiError == .unauthorized {
            needsLogin = true; showLogin = true
            SharedStore.defaults.set(true, forKey: "needsLogin")
            loginMessage = apiError.localizedDescription
        } else if error as? APIError == .connection {
            serverReachable = false; errorMessage = nil
        } else {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Datos del día

    func refresh() async {
        reloadLocal()
        guard let client, !needsLogin else { return }
        let shortClient = client.withTimeout(5)
        isLoading = true
        defer { isLoading = false }
        do {
            let requestedDay = day
            let beganAt = Date()
            async let summary = shortClient.summary(.day, day: requestedDay)
            async let freq = shortClient.frequent()
            let (s, f) = try await (summary, freq)
            SharedStore.save(summary: s, requestedDay: requestedDay, fetchedAt: beganAt)
            frequent = f; errorMessage = nil; serverReachable = true
            reloadLocal()
            if isToday {
                _ = await WidgetRefresher.refresh(using: nil)
                if let data = try? JSONEncoder().encode(Cache(today: s, frequent: f)) { SharedStore.defaults.set(data, forKey: cacheKey) }
            }
        } catch { report(error) }
    }

    func move(days: Int) async {
        guard let date = DayFormat.parse(day), let next = Calendar.current.date(byAdding: .day, value: days, to: date) else { return }
        day = DayFormat.day(next)
        await refresh()
    }

    func goToday() async { day = DayFormat.day(Date()); await refresh() }

    func loadStatus() async {
        guard let client else { return }
        do {
            let fresh = try await client.withTimeout(5).status()
            status = fresh
            fresh.mealSchedule?.save()
        } catch { report(error) }
    }

    // MARK: Registrar

    func save(_ input: EntryInput) async throws {
        try await send(PendingOp(kind: .create(input)))
    }

    func update(_ entry: Entry, with input: EntryInput) async throws {
        try Outbox.edit(input, revision: entry.revision)
        localChanged()
    }

    func delete(_ entry: Entry) async {
        do { try await send(PendingOp(kind: .delete(uid: entry.uid, title: entry.title, revision: entry.revision))) }
        catch { report(error) }
    }

    /// El guardado local termina antes de intentar cualquier petición de red.
    private func send(_ op: PendingOp) async throws {
        try Outbox.add(op)
        localChanged()
    }

    func reloadLocal() {
        needsLogin = SharedStore.defaults.bool(forKey: "needsLogin")
        do {
            let local = try Outbox.read()
            pending = local.ops
            let cached = SharedStore.cachedSummary(.day, day: day)
            today = LocalRecords.day(cached?.value, date: day, confirmed: local.confirmed, pending: pending,
                                     health: local.confirmedHealth ?? [], cachedAt: cached?.fetchedAt, acknowledgedAt: local.acknowledgedAt ?? [:])
        } catch { errorMessage = "No se pudieron leer los registros del iPhone: \(error.localizedDescription)" }
    }

    private func localChanged() {
        reloadLocal()
        Task {
            _ = await WidgetRefresher.refresh(using: nil)
            await sync()
        }
    }

    var localCount: Int {
        Set(pending.compactMap { op -> String? in
            switch op.kind {
            case .create(let input), .update(let input, _): return input.date == day && (input.kcal != nil || input.kind == .agua) ? input.uid : nil
            default: return nil
            }
        }).count
    }

    var connectionLine: String { connectionLine(at: SharedStore.cachedSummary(.day, day: day)?.fetchedAt) }

    func connectionLine(at date: Date?) -> String {
        let stamp = date.map { "datos del " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "sin datos descargados"
        return "Sin conexión con tu servidor · \(stamp) · \(pending.filter { $0.answer == nil }.count) cambios guardados en el iPhone"
    }

    func queueEstimate(text: String, photo: Data?, kind: EntryKind, meal: Meal?, at moment: Date, source: String) throws {
        let name = try photo.map(Outbox.savePhoto)
        do {
            try Outbox.add(PendingOp(kind: .estimate(text: text, kind: kind, meal: meal, at: moment, photo: name, source: source, autoSave: false)))
        } catch { if let name { Outbox.deletePhoto(name) }; throw error }
        localChanged()
    }

    func confirmPending(_ op: PendingOp) async throws {
        guard let proposal = op.proposal, case .estimate(_, _, let meal, let moment, let photo, let source, _) = op.kind else { return }
        try Outbox.confirm(op.id, input: EntryInput(proposal: proposal, at: moment, meal: meal, source: photo == nil ? source : "foto"))
        localChanged()
        if EstimateCenter.shared.job?.queueID == op.id { await EstimateCenter.shared.complete() }
    }

    func discardPending(_ op: PendingOp) {
        do {
            try Outbox.remove(op.id); localChanged()
            if EstimateCenter.shared.job?.queueID == op.id { Task { await EstimateCenter.shared.complete() } }
        }
        catch { report(error) }
    }

    func retryPending(_ op: PendingOp) {
        do {
            try Outbox.update { ops in if let i = ops.firstIndex(where: { $0.id == op.id }) { ops[i].error = nil } }
            localChanged()
        } catch { report(error) }
    }

    @discardableResult
    func sendPending() async -> Bool {
        guard let client, !isSendingPending, !needsLogin else { return false }
        isSendingPending = true
        defer { isSendingPending = false; reloadLocal() }
        do { try await Outbox.sync(client: client) }
        catch { report(error); await EstimateCenter.shared.reloadQueued(); return false }
        await EstimateCenter.shared.reloadQueued()
        return true
    }

    func relog(_ item: FrequentItem) async throws {
        let now = Date()
        try await save(EntryInput(kind: item.kind, meal: item.kind == .comida ? Meal.forTime(now) : nil, title: item.title, at: now,
                                  kcal: item.kcal, proteinG: item.proteinG, carbsG: item.carbsG, fatG: item.fatG,
                                  drinks: item.drinks, items: item.items, source: "frecuente"))
    }

    func addWater(_ ml: Int) async {
        do { try await save(EntryInput(kind: .agua, title: "Agua", waterMl: ml, source: "manual")) } catch { report(error) }
    }

    func saveWeight(_ kg: Double) async throws {
        try await HealthService.shared.requestAuthorization()
        try await HealthService.shared.saveWeight(kg)
        let days = await HealthService.shared.days(from: Calendar.current.startOfDay(for: Date()), to: Date())
        if !days.isEmpty { try await send(PendingOp(kind: .health(days))) }
    }

    // MARK: Sincronización con Apple Salud

    /// 0) Envía lo pendiente. 1) Envía al servidor los resúmenes diarios de Salud. 2) Copia a Salud los registros nuevos, editados o borrados.
    func sync(background: Bool = false) async {
        reloadLocal()
        guard let client, !isSyncing, !needsLogin else { return }
        isSyncing = true
        defer { isSyncing = false }
        serverReachable = await client.reachable()
        guard serverReachable, !Task.isCancelled else { errorMessage = nil; return }
        if !background, UIApplication.shared.applicationState == .active, HealthService.shared.isAvailable, !SharedStore.defaults.bool(forKey: healthAskedKey) {
            try? await HealthService.shared.requestAuthorization()
            SharedStore.defaults.set(true, forKey: healthAskedKey)
        }
        guard await sendPending() else { return }
        guard serverReachable, !needsLogin, !Task.isCancelled else { return }
        await loadStatus()  // trae los horarios de comidas vigentes
        guard serverReachable, !needsLogin, !Task.isCancelled else { return }
        await uploadHealth(force: false)
        await pullToHealth()
        await refresh()
        if serverReachable && !needsLogin && !Task.isCancelled {
            lastSync = Date()
            SharedStore.defaults.set(lastSync, forKey: "lastSync")
        }
    }

    func connectHealth() async {
        do {
            try await HealthService.shared.requestAuthorization()
            SharedStore.defaults.set(true, forKey: healthAskedKey)
            SharedStore.defaults.removeObject(forKey: healthKey)  // reenviar el historial completo
            await sync()
        } catch { report(error) }
    }

    private func uploadHealth(force: Bool) async {
        guard let client, HealthService.shared.isAvailable else { return }
        let calendar = Calendar.current
        let now = Date()
        var start = calendar.date(byAdding: .day, value: -365, to: now)!  // primera vez: un año para el resumen anual
        if !force, let last = SharedStore.defaults.string(forKey: healthKey), let lastDate = DayFormat.parse(last) {
            start = calendar.date(byAdding: .day, value: -3, to: lastDate)!  // el sueño y los datos del Watch llegan tarde
        } else if force {
            start = calendar.date(byAdding: .day, value: -3, to: now)!
        }
        let days = await HealthService.shared.days(from: start, to: now)
        guard !days.isEmpty else { return }
        do {
            _ = try await client.upload(health: days)
            SharedStore.defaults.set(DayFormat.day(now), forKey: healthKey)
            syncMessage = nil
        } catch {
            if error as? APIError == .connection || error as? APIError == .unauthorized { report(error) }
            else { syncMessage = "No se enviaron los datos de Salud: \(error.localizedDescription)" }
        }
    }

    private func pullToHealth() async {
        guard let client else { return }
        do {
            if let problem = try await HealthSync.pull(client: client) { syncMessage = problem }
        } catch { report(error) }
    }
}
