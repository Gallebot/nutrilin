import Foundation
import Darwin

/// Algo guardado en el iPhone que espera al servidor. Los registros llevan su `uid`: si el envío se repite, el servidor no los duplica.
struct PendingOp: Codable, Identifiable, Sendable {
    enum Kind: Codable, Sendable {
        case health([HealthDay])
        case question(text: String, history: [ChatMessage])
        case create(EntryInput)
        case update(EntryInput, revision: Int)
        case delete(uid: String, title: String, revision: Int)
        /// Foto/texto para Gemini. Con `autoSave` (Atajos y Siri) se guarda sin preguntar; si no, queda para confirmar.
        case estimate(text: String, kind: EntryKind, meal: Meal?, at: Date, photo: String?, source: String, autoSave: Bool)
    }
    var id = UUID()
    var kind: Kind
    /// Estimación lista para que la confirmes.
    var proposal: Proposal?
    var error: String?
    var answer: ChatMessage?

    var title: String {
        switch kind {
        case .health: return "Datos de Apple Salud"
        case .question(let text, _): return text
        case .create(let input): return input.title
        case .update(let input, _): return "Edición: \(input.title)"
        case .delete(_, let title, _): return "Eliminar: \(title)"
        case .estimate(let text, _, _, _, let photo, _, _): return proposal?.title ?? (text.isEmpty ? (photo == nil ? "Registro" : "Foto de comida") : text)
        }
    }
    var kcal: Int? {
        if case .create(let input) = kind { return input.kcal }
        return proposal?.kcal
    }
    var awaitsConfirmation: Bool { proposal != nil }
    var uid: String? {
        switch kind {
        case .create(let input), .update(let input, _): return input.uid
        case .delete(let uid, _, _): return uid
        default: return nil
        }
    }
    var needsSending: Bool { error == nil && proposal == nil && answer == nil }

}

/// Archivo atómico en el App Group, protegido entre procesos. Nunca se sobreescribe una cola que no se pudo leer.
enum Outbox {
    static let changed = Notification.Name("NutrilinOutboxChanged")
    static var defaults = SharedStore.defaults
    static var folder = SharedStore.container.appending(path: "outbox", directoryHint: .isDirectory)
    static var photoFolder: URL { folder.appending(path: "pendientes", directoryHint: .isDirectory) }
    private static var legacyPhotos: URL { URL.applicationSupportDirectory.appending(path: "pendientes") }

    struct State: Codable {
        var ops: [PendingOp] = []
        // Las revisiones permiten proyectar cambios sobre snapshots de distintos momentos sin duplicar totales.
        var confirmed: [Entry] = []
        var acknowledgedAt: [String: Date]? = [:]
        var confirmedHealth: [HealthDay]?
    }

    static func read() throws -> State {
        try locked { try readUnlocked() }
    }
    static func load() -> [PendingOp] { (try? read().ops) ?? [] }

    private static func readUnlocked() throws -> State {
        let url = folder.appending(path: "queue.json")
        let state: State
        if FileManager.default.fileExists(atPath: url.path) {
            state = try JSONDecoder().decode(State.self, from: Data(contentsOf: url))
        } else {
            let legacy = try defaults.data(forKey: "outbox").map { try JSONDecoder().decode([PendingOp].self, from: $0) } ?? []
            state = State(ops: legacy)
        }
        for op in state.ops {
            guard case .estimate(_, _, _, _, let photo?, _, _) = op.kind else { continue }
            let target = photoFolder.appending(path: photo)
            let old = legacyPhotos.appending(path: photo)
            if !FileManager.default.fileExists(atPath: target.path), FileManager.default.fileExists(atPath: old.path) {
                try FileManager.default.createDirectory(at: photoFolder, withIntermediateDirectories: true)
                try Data(contentsOf: old).write(to: target, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        }
        return state
    }

    @discardableResult
    static func change(_ edit: (inout State) throws -> Void) throws -> State {
        let result = try locked {
            var state = try readUnlocked()
            try edit(&state)
            try JSONEncoder().encode(state).write(to: folder.appending(path: "queue.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return state
        }
        NotificationCenter.default.post(name: changed, object: nil)
        return result
    }

    @discardableResult
    static func update(_ edit: (inout [PendingOp]) -> Void) throws -> [PendingOp] {
        try change { edit(&$0.ops) }.ops
    }

    static func add(_ op: PendingOp) throws {
        try update { ops in
            if let i = ops.firstIndex(where: { $0.id == op.id }) { ops[i] = op }
            else { ops.append(op) }
        }
    }

    /// Una corrección sustituye los cambios bloqueados por el rechazo; el nuevo cuerpo lleva otra clave de intento.
    static func edit(_ input: EntryInput, revision: Int) throws {
        try update { ops in
            var kind = PendingOp.Kind.update(input, revision: revision)
            if let rejected = ops.first(where: { $0.uid == input.uid && $0.error != nil }) {
                if case .create = rejected.kind { kind = .create(input) }
                ops.removeAll { $0.uid == input.uid }
            }
            ops.append(PendingOp(kind: kind))
        }
    }

    static func remove(_ id: UUID) throws {
        var photo: String?
        try update { ops in
            if let op = ops.first(where: { $0.id == id }), case .estimate(_, _, _, _, let name, _, _) = op.kind { photo = name }
            ops.removeAll { $0.id == id }
        }
        if let photo { deletePhoto(photo) }
    }

    /// Confirmar sustituye la estimación en la misma escritura: no hay ventana para guardar dos veces.
    static func confirm(_ id: UUID, input: EntryInput) throws {
        var photo: String?
        try change { state in
            guard let i = state.ops.firstIndex(where: { $0.id == id }) else {
                if state.confirmed.contains(where: { $0.uid == id.uuidString }) { return }
                throw APIError.validation("Esta estimación ya no está pendiente. Revisa tus registros.")
            }
            if case .create = state.ops[i].kind { return }
            guard case .estimate(_, _, _, _, let name, _, _) = state.ops[i].kind else {
                throw APIError.validation("Este pendiente no es una estimación.")
            }
            photo = name
            var input = input; input.uid = id.uuidString
            state.ops[i].kind = .create(input); state.ops[i].proposal = nil; state.ops[i].error = nil
        }
        if let photo { deletePhoto(photo) }
    }

    static func savePhoto(_ jpeg: Data) throws -> String {
        try FileManager.default.createDirectory(at: photoFolder, withIntermediateDirectories: true)
        let name = UUID().uuidString + ".jpg"
        try jpeg.write(to: photoFolder.appending(path: name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return name
    }
    static func photo(_ name: String) -> Data? {
        (try? Data(contentsOf: photoFolder.appending(path: name))) ?? (try? Data(contentsOf: legacyPhotos.appending(path: name)))
    }
    static func deletePhoto(_ name: String) {
        try? FileManager.default.removeItem(at: photoFolder.appending(path: name))
        try? FileManager.default.removeItem(at: legacyPhotos.appending(path: name))
    }

    private static let localLock = NSLock()
    private static func locked<T>(_ body: () throws -> T) throws -> T {
        localLock.lock(); defer { localLock.unlock() }
        let fd = try lockFile("storage.lock", nonblocking: false)
        defer { close(fd) }
        return try body()
    }

    private static func lockFile(_ name: String, nonblocking: Bool) throws -> Int32 {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = open(folder.appending(path: name).path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(fd, LOCK_EX | (nonblocking ? LOCK_NB : 0)) == 0 else {
            let code = errno; close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return fd
    }

    /// Un solo remitente entre app, Atajos y widget. El SO libera el bloqueo si termina el proceso.
    static func sync(client: APIClient) async throws {
        let fd: Int32
        do { fd = try lockFile("sender.lock", nonblocking: true) }
        catch let error as POSIXError where error.code == .EWOULDBLOCK { return }
        defer { close(fd) }
        var blocked = Set<String>()
        for id in try read().ops.map(\.id) {
            while let op = try read().ops.first(where: { $0.id == id }) {
                if let uid = op.uid, blocked.contains(uid) { break }
                guard op.needsSending else { if let uid = op.uid, op.error != nil { blocked.insert(uid) }; break }
                try Task.checkCancellation()
                do {
                    try await perform(op, client: client.identified(by: op.id.uuidString))
                } catch let error as APIError {
                    switch error {
                    case .validation, .conflict:
                        try update { ops in if let i = ops.firstIndex(where: { $0.id == id }) { ops[i].error = error.localizedDescription } }
                        if let uid = op.uid { blocked.insert(uid) }
                    default: throw error  // red, 401, 429, 5xx, IA: conservar y reintentar
                    }
                    break
                }
            }
        }
    }

    private static func perform(_ op: PendingOp, client: APIClient) async throws {
        let entry: Entry
        switch op.kind {
        case .health(let days):
            _ = try await client.upload(health: days)
            try change { state in
                var health = state.confirmedHealth ?? []
                let dates = Set(days.map(\.date))
                health.removeAll { dates.contains($0.date) }; health.append(contentsOf: days)
                state.confirmedHealth = health
                var stamps = state.acknowledgedAt ?? [:]
                for day in days { stamps["health:" + day.date] = Date() }
                state.acknowledgedAt = stamps
                state.ops.removeAll { $0.id == op.id }
            }
            return
        case .question(let text, let history):
            let result = try await client.ask(text, history: history)
            try update { ops in
                if let i = ops.firstIndex(where: { $0.id == op.id }) { ops[i].answer = ChatMessage(role: .model, text: result.answer, engine: "Gemini · " + result.model) }
            }
            return
        case .create(let input): entry = try await client.create(input)
        case .update(let input, let revision):
            let latest = try read().confirmed.filter { $0.uid == input.uid }.map(\.revision).max() ?? revision
            entry = try await client.update(input, revision: max(revision, latest))
        case .delete(let uid, _, let revision):
            let latest = try read().confirmed.filter { $0.uid == uid }.map(\.revision).max() ?? revision
            entry = try await client.delete(uid: uid, revision: max(revision, latest))
        case .estimate(let text, let kind, let meal, let moment, let photo, let source, let autoSave):
            let client = client.identified(by: op.id.uuidString + "-estimate")
            let proposal: Proposal
            if let photo {
                guard let jpeg = Self.photo(photo) else {
                    if Bundle.main.bundleURL.pathExtension == "appex" { throw APIError.connection }
                    throw APIError.validation("No se encontró la foto guardada. Vuelve a adjuntarla.")
                }
                proposal = try await client.estimate(photo: jpeg, text: text, meal: meal, kind: kind)
            } else { proposal = try await client.estimate(text: text, meal: meal, kind: kind) }
            try update { ops in
                guard let i = ops.firstIndex(where: { $0.id == op.id }) else { return }
                if autoSave {
                    var input = EntryInput(proposal: proposal, at: moment, meal: meal, source: source)
                    input.uid = op.id.uuidString
                    ops[i].kind = .create(input)
                } else { ops[i].proposal = proposal }
            }
            if autoSave, let photo { deletePhoto(photo) }
            return
        }
        try change { state in
            state.confirmed.removeAll { $0.receiptKey == entry.receiptKey }
            state.confirmed.append(entry)
            var dates = state.acknowledgedAt ?? [:]; dates[entry.receiptKey] = dates[entry.receiptKey] ?? Date(); state.acknowledgedAt = dates
            state.ops.removeAll { $0.id == op.id }
        }
    }
}
