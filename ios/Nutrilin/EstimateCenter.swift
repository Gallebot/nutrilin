import ActivityKit
import Foundation
import UIKit

/// Estimación de comida con Gemini que sigue aunque salgas de la app.
///
/// - Texto y foto pasan primero por la cola compartida y se estiman cuando el servidor responde.
/// - La sesión anterior se reconecta sólo para recoger respuestas de versiones previas.
/// - Una Live Activity muestra el progreso, el resultado y los botones Guardar / Volver a estimar / Descartar.
/// - La estimación pendiente (y su foto) se guarda en disco para sobrevivir a que iOS cierre la app.
@MainActor
final class EstimateCenter: ObservableObject {
    static let shared = EstimateCenter()
    nonisolated static let sessionID = "com.gallebot.nutrilin.estimate"

    typealias Phase = EstimateActivityAttributes.ContentState.Phase
    typealias NutrilinActivity = Activity<EstimateActivityAttributes>

    struct Job: Codable, Equatable {
        var id = UUID()
        /// Cambia en cada consulta: las respuestas de consultas anteriores se ignoran.
        var attempt = UUID()
        var text: String
        var meal: Meal
        var moment: Date
        var hasPhoto: Bool
        var phase: Phase = .estimating
        var startedAt = Date()
        var expectedSeconds: Double
        var proposal: Proposal?
        var error: String?
        var queueID: UUID?
    }

    @Published private(set) var job: Job?
    /// Lo entrega iOS al despertar la app por la sesión en segundo plano; se llama al procesar sus eventos.
    var backgroundCompletion: (() -> Void)?

    private let transfer = EstimateTransfer()
    /// Última actualización de la Live Activity; iOS no debe suspender la app antes de que termine.
    private var pendingUpdate: Task<Void, Never>?

    private static let folder = URL.applicationSupportDirectory.appending(path: "estimacion", directoryHint: .isDirectory)
    private static var jobURL: URL { folder.appending(path: "pendiente.json") }
    private static var photoURL: URL { folder.appending(path: "foto.jpg") }

    private init() {
        job = (try? Data(contentsOf: Self.jobURL)).flatMap { try? JSONDecoder().decode(Job.self, from: $0) }
        transfer.onFinish = { [weak self] attempt, result in self?.finished(attempt: attempt, result: result) }
        transfer.onEventsFinished = { [weak self] in
            Task { @MainActor in
                await self?.pendingUpdate?.value
                self?.backgroundCompletion?()
                self?.backgroundCompletion = nil
            }
        }
        transfer.connect()
        Task { await recoverInterrupted() }
    }

    var photo: UIImage? {
        job?.hasPhoto == true ? UIImage(contentsOfFile: Self.photoURL.path) : nil
    }

    // MARK: Acciones

    /// Nueva estimación (o repetición desde la app con otra descripción). Reutiliza la Live Activity abierta.
    func start(text: String, photo: Data?, meal: Meal, moment: Date, replacing: Bool = false) async {
        do { try savePhoto(photo) } catch {
            job = Job(text: text, meal: meal, moment: moment, hasPhoto: photo != nil, expectedSeconds: 0)
            fail("No se pudo guardar la foto en el iPhone: \(error.localizedDescription)"); return
        }
        var next = Job(text: text, meal: meal, moment: moment, hasPhoto: photo != nil,
                       expectedSeconds: Self.expectedSeconds(photo: photo != nil))
        if replacing, let job { next.id = job.id }
        await send(next, replacing: replacing)
    }

    /// Repite la consulta, opcionalmente con una respuesta a la pregunta de Gemini (como en la app).
    func reestimate(answer: String?) async {
        guard var next = job, next.phase != .saving else { return }
        if let answer = answer?.trimmingCharacters(in: .whitespacesAndNewlines), !answer.isEmpty {
            next.text = [next.text, answer].filter { !$0.isEmpty }.joined(separator: ". ")
        }
        next.attempt = UUID()
        next.phase = .estimating
        next.startedAt = Date()
        next.expectedSeconds = Self.expectedSeconds(photo: next.hasPhoto)
        next.proposal = nil
        next.error = nil
        await send(next, replacing: true)
    }

    /// Guardar desde la Live Activity: usa la propuesta tal cual, con el momento y la hora elegidos al registrar.
    func saveFromActivity() async {
        guard var current = job, current.phase == .ready, let proposal = current.proposal else { return }
        do {
            var input = EntryInput(proposal: proposal, at: current.moment, meal: current.meal, source: current.hasPhoto ? "foto" : "texto")
            input.uid = (current.queueID ?? current.id).uuidString
            if let id = current.queueID { try Outbox.confirm(id, input: input) }
            else { try Outbox.add(PendingOp(kind: .create(input))) }
            let saved = EstimateActivityAttributes.ContentState(
                phase: .saved, startedAt: current.startedAt, expectedSeconds: current.expectedSeconds,
                hasPhoto: current.hasPhoto, title: input.title, kcal: input.kcal,
                detail: "Guardado en el iPhone; se sincroniza cuando tu servidor esté disponible")
            clear()
            await endActivity(showing: saved)
            _ = await WidgetRefresher.refresh(using: nil)
            if let client = SharedStore.client() {
                await IntentSync.attempt(client)
            }
        } catch {
            current.error = "No se pudo guardar en el iPhone: \(error.localizedDescription)"
            update(current)
            await refreshActivity()
        }
    }

    /// La app ya guardó la estimación: cierra la Live Activity.
    func complete() async {
        if let id = job?.queueID, let op = Outbox.load().first(where: { $0.id == id }), case .estimate = op.kind {
            do { try Outbox.remove(id) } catch { fail(error.localizedDescription); return }
        }
        clear()
        await endActivity(showing: nil)
    }

    func discard() async {
        transfer.cancelAll()
        if let id = job?.queueID {
            do { try Outbox.remove(id) } catch { fail(error.localizedDescription); return }
        }
        clear()
        await endActivity(showing: nil)
    }

    func perform(_ action: EstimateAction) async {
        switch action {
        case .save: await saveFromActivity()
        case .reestimate(let answer): await reestimate(answer: answer)
        case .discard: await discard()
        }
    }

    // MARK: Consulta

    private func send(_ next: Job, replacing: Bool = false) async {
        transfer.cancelAll()
        var next = next
        do {
            let photo: String?
            if next.hasPhoto {
                photo = try Outbox.savePhoto(Data(contentsOf: Self.photoURL))
            } else { photo = nil }
            let previous = replacing ? job?.queueID : nil
            let op = PendingOp(id: next.attempt,
                               kind: .estimate(text: next.text, kind: .comida, meal: next.meal, at: next.moment,
                                               photo: photo, source: next.hasPhoto ? "foto" : "texto", autoSave: false),
                               proposal: next.proposal)
            try Outbox.add(op)
            if let previous, previous != op.id { try Outbox.remove(previous) }
            next.queueID = op.id
            next.phase = next.proposal == nil ? .queued : .ready
            update(next)
            await refreshActivity()
            Task { @MainActor [weak self] in
                guard let self, let client = SharedStore.client(), !SharedStore.defaults.bool(forKey: "needsLogin"), await client.reachable() else { return }
                if var current = self.job, current.queueID == op.id {
                    current.phase = .estimating; self.update(current)
                    await self.refreshActivity()
                }
                do { try await Outbox.sync(client: client) }
                catch APIError.unauthorized { SharedStore.defaults.set(true, forKey: "needsLogin") }
                catch { /* La cola conserva los errores transitorios para el siguiente intento. */ }
                await self.reloadQueued()
            }
        } catch { fail("No se pudo guardar en el iPhone: \(error.localizedDescription)") }
    }

    func reloadQueued() async {
        guard var current = job, let id = current.queueID else { return }
        guard let op = Outbox.load().first(where: { $0.id == id }) else {
            clear(); await endActivity(showing: nil); return
        }
        if let proposal = op.proposal {
            current.phase = .ready; current.proposal = proposal; current.error = nil
            if let meal = proposal.meal { current.meal = meal }
        } else if let error = op.error {
            current.phase = .failed; current.error = error
        } else { current.phase = .queued; current.error = nil }
        update(current)
        await refreshActivity()
    }

    private func finished(attempt: UUID, result: Result<Proposal, Error>) {
        guard var current = job, current.attempt == attempt, current.phase != .saving else { return }
        switch result {
        case .success(let proposal):
            if let id = current.queueID {
                do { try Outbox.update { ops in if let i = ops.firstIndex(where: { $0.id == id }) { ops[i].proposal = proposal } } }
                catch { fail(error.localizedDescription); return }
            }
            current.phase = .ready
            current.proposal = proposal
            current.error = nil
            if proposal.kind == .comida, let meal = proposal.meal { current.meal = meal }
            Self.record(seconds: Date().timeIntervalSince(current.startedAt), photo: current.hasPhoto)
        case .failure(let error):
            if error is CancellationError { return }
            if error as? APIError == .connection || error as? APIError == .unauthorized {
                current.phase = .queued; current.error = nil
                if error as? APIError == .unauthorized { SharedStore.defaults.set(true, forKey: "needsLogin") }
            } else { current.phase = .failed; current.error = error.localizedDescription }
        }
        update(current)
        let alert = UIApplication.shared.applicationState != .active
        pendingUpdate = Task { await refreshActivity(alert: alert) }
    }

    private func fail(_ message: String) {
        guard var current = job else { return }
        current.phase = .failed
        current.error = message
        update(current)
        pendingUpdate = Task { await refreshActivity() }
    }

    /// Recupera el borrador previo y lo incorpora a la cola compartida.
    private func recoverInterrupted() async {
        guard let current = job else { return }
        if current.queueID == nil { await send(current) }
        else { await reloadQueued() }
    }

    // MARK: Live Activity

    private var activity: NutrilinActivity? { NutrilinActivity.activities.first }

    private func refreshActivity(alert: Bool = false) async {
        guard let job else { return }
        let content = ActivityContent(state: contentState(for: job), staleDate: nil)
        if let activity {
            if alert {
                let body = job.phase == .ready
                    ? "\(job.proposal?.title ?? "Comida"): \(Num.kcal(job.proposal?.kcal)) kcal"
                    : (job.error ?? "No se pudo estimar.")
                await activity.update(content, alertConfiguration: AlertConfiguration(
                    title: job.phase == .ready ? "Estimación lista" : "No se pudo estimar",
                    body: "\(body)", sound: .default))
            } else {
                await activity.update(content)
            }
        } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            // Solo se puede iniciar con la app en primer plano; si falla, la estimación sigue en la app.
            _ = try? NutrilinActivity.request(attributes: .init(createdAt: Date()), content: content, pushType: nil)
        }
    }

    private func endActivity(showing state: EstimateActivityAttributes.ContentState?) async {
        for activity in NutrilinActivity.activities {
            if let state {
                await activity.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .after(Date().addingTimeInterval(8)))
            } else {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    private func contentState(for job: Job) -> EstimateActivityAttributes.ContentState {
        let proposal = job.proposal
        let detail: String? = switch job.phase {
        case .queued: "Guardado para estimarse al sincronizar"
        case .estimating, .saving, .saved: job.text.isEmpty ? nil : job.text
        case .ready: job.error ?? proposal.map(Self.breakdown)
        case .failed: job.error
        }
        let question = proposal?.question?.trimmingCharacters(in: .whitespacesAndNewlines)
        return .init(phase: job.phase, startedAt: job.startedAt, expectedSeconds: job.expectedSeconds, hasPhoto: job.hasPhoto,
                     title: proposal?.title, kcal: proposal?.kcal, detail: detail, confidence: proposal?.confidence,
                     question: question?.isEmpty == false ? question : nil, answers: proposal?.answers ?? [])
    }

    /// «Taco de pastor · Agua de horchata +2»
    private static func breakdown(_ proposal: Proposal) -> String {
        let names = proposal.items.map(\.name)
        let shown = names.prefix(2).joined(separator: " · ")
        return names.count > 2 ? "\(shown) +\(names.count - 2)" : shown
    }

    // MARK: Disco

    private func update(_ next: Job) {
        job = next
        do {
            try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: Self.jobURL, options: .atomic)
        } catch {}
    }

    private func clear() {
        job = nil
        try? FileManager.default.removeItem(at: Self.jobURL)
        try? FileManager.default.removeItem(at: Self.photoURL)
    }

    private func savePhoto(_ data: Data?) throws {
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        if let data { try data.write(to: Self.photoURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) } else { try? FileManager.default.removeItem(at: Self.photoURL) }
    }

    /// Duración esperada de la consulta, aprendida de las anteriores (con foto tarda más).
    private static func expectedSeconds(photo: Bool) -> Double {
        let saved = SharedStore.defaults.double(forKey: durationKey(photo))
        return saved > 0 ? saved : (photo ? 15 : 8)
    }

    private static func record(seconds: Double, photo: Bool) {
        let blended = expectedSeconds(photo: photo) * 0.6 + seconds * 0.4
        SharedStore.defaults.set(min(60, max(3, blended)), forKey: durationKey(photo))
    }

    private static func durationKey(_ photo: Bool) -> String { photo ? "estimateSecondsPhoto" : "estimateSecondsText" }
}

/// Delegado de la URLSession en segundo plano. Sus llamadas llegan en la cola principal.
final class EstimateTransfer: NSObject, URLSessionDataDelegate {
    var onFinish: (@MainActor (UUID, Result<Proposal, Error>) -> Void)?
    var onEventsFinished: (@MainActor () -> Void)?
    private var received: [Int: Data] = [:]

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: EstimateCenter.sessionID)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 600
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    /// Reconecta con la sesión para recibir respuestas que llegaron con la app cerrada.
    func connect() { _ = session }

    func cancelAll() {
        session.getAllTasks { tasks in tasks.forEach { $0.cancel() } }
    }

    private static func bodyFile(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appending(path: "estimacion-\(name).body")
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        received[dataTask.taskIdentifier, default: Data()].append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let data = received.removeValue(forKey: task.taskIdentifier) ?? Data()
        guard let name = task.taskDescription, let attempt = UUID(uuidString: name) else { return }
        try? FileManager.default.removeItem(at: Self.bodyFile(name))
        if let error = error as? URLError, error.code == .cancelled { return }
        let result: Result<Proposal, Error>
        if error != nil {
            result = .failure(APIError.connection)
        } else if let response = task.response {
            result = Result { try APIClient.decode(data, response) }
        } else {
            result = .failure(APIError.incompatible)
        }
        MainActor.assumeIsolated { onFinish?(attempt, result) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated { onEventsFinished?() }
    }
}
