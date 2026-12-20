import AppIntents
import BackgroundTasks
import Foundation

/// Registrar agua. Lo usan el botón del widget y Atajos. La app lo copia a Apple Salud en su siguiente sincronización.
struct AddWaterIntent: AppIntent {
    static let title: LocalizedStringResource = "Registrar agua"
    static let description = IntentDescription("Suma un vaso de agua a tu registro de hoy en Nutrilin.")

    @Parameter(title: "Mililitros", default: 250, inclusiveRange: (50, 3000))
    var milliliters: Int

    init() {}
    init(milliliters: Int) { self.milliliters = milliliters }

    static var parameterSummary: some ParameterSummary { Summary("Registrar \(\.$milliliters) ml de agua") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let client = SharedStore.client() else {
            throw IntentMessage("Abre Nutrilin e inicia sesión primero.")
        }
        let input = EntryInput(kind: .agua, title: "Agua", waterMl: milliliters, source: "atajo")
        let op = PendingOp(kind: .create(input))
        try Outbox.add(op)
        await IntentSync.attempt(client)
        if Outbox.load().contains(where: { $0.id == op.id }) {
            return .result(dialog: IntentDialog(stringLiteral: IntentSync.queuedLine))
        }
        let snapshot = SharedStore.localSnapshot
        return .result(dialog: "Listo: \(milliliters) ml de agua. Hoy llevas \(Num.liters(snapshot.waterMl)).")
    }
}

/// Error con mensaje en español para Siri y Atajos.
struct IntentMessage: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

/// Cada intento de un Atajo usa un plazo corto; la cola queda intacta si se suspende el proceso.
enum IntentSync {
    static let queuedLine = "Guardado en el iPhone; se sincroniza solo cuando tu servidor esté disponible."

    static func attempt(_ client: APIClient) async {
        defer { BackgroundSync.schedule() }
        _ = await WidgetRefresher.refresh(using: nil)
        guard !SharedStore.defaults.bool(forKey: "needsLogin") else { return }
        let short = client.withTimeout(4)
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await Outbox.sync(client: short) }
                group.addTask { try await Task.sleep(for: .seconds(4)); throw CancellationError() }
                defer { group.cancelAll() }
                _ = try await group.next()
            }
        }
        catch APIError.unauthorized { SharedStore.defaults.set(true, forKey: "needsLogin") }
        catch { /* Lo guardado permanece en la cola. */ }
        _ = await WidgetRefresher.refresh(using: nil)
    }
}

/// Las extensiones pueden programarla; sólo la app registra y ejecuta la tarea.
enum BackgroundSync {
    static let identifier = "com.gallebot.nutrilin.sync"

    static func schedule() {
        guard Outbox.load().contains(where: { $0.answer == nil }) else { return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date().addingTimeInterval(60)
        do {
            try BGTaskScheduler.shared.submit(request)
            SharedStore.defaults.removeObject(forKey: "backgroundSyncError")
        } catch { SharedStore.defaults.set(error.localizedDescription, forKey: "backgroundSyncError") }
    }
}
