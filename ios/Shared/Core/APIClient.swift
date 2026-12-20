import Foundation

enum APIError: LocalizedError, Equatable {
    case validation(String)
    case unauthorized
    case conflict(String)
    case server(String)
    case ai(String)
    case connection
    case incompatible

    var errorDescription: String? {
        switch self {
        case .validation(let m), .conflict(let m), .server(let m), .ai(let m): return m
        case .unauthorized: return "La sesión venció. Vuelve a iniciar sesión."
        case .connection: return "Sin conexión con tu servidor. Tus cambios se guardan en el iPhone."
        case .incompatible: return "El servidor no devolvió una respuesta compatible. Comprueba la dirección."
        }
    }
}

enum ServerAddress {
    static let suggested = "https://my-server.example.ts.net:8443"

    static func parse(_ raw: String) throws -> URL {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: value), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/", url.scheme?.lowercased() == "https" || isLocalDebug(url) else {
            throw APIError.validation("Usa la dirección HTTPS del servidor, sin rutas ni credenciales: \(suggested)")
        }
        return url
    }

    /// Solo en compilaciones de depuración: permite http://localhost para probar en el simulador.
    private static func isLocalDebug(_ url: URL) -> Bool {
        #if DEBUG
        return url.scheme == "http" && ["localhost", "127.0.0.1"].contains(url.host ?? "")
        #else
        return false
        #endif
    }
}

struct SessionResponse: Codable, Sendable {
    let token: String
    let expiresAt: String
}

private struct APIErrorBody: Decodable {
    struct Detail: Decodable { let code: String; let message: String }
    let error: Detail
}
private struct LoginInput: Encodable { let password: String; let deviceName: String }
private struct OK: Decodable { let ok: Bool }
private struct Saved: Decodable { let saved: Int }
private struct Items<T: Decodable>: Decodable { let items: [T] }
private struct HealthUpload: Encodable { let days: [HealthDay] }
private struct Question: Encodable { let question: String; let history: [Turn] }
private struct Turn: Encodable { let role: String; let text: String }
struct AssistantAnswer: Decodable, Sendable { let answer: String; let model: String }
private struct EstimateText: Encodable { let text: String; let meal: String?; let kind: String? }

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum JSON {
    static var decoder: JSONDecoder { let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase; return d }
    static var encoder: JSONEncoder { let e = JSONEncoder(); e.keyEncodingStrategy = .convertToSnakeCase; return e }
}

struct APIClient: Sendable {
    let baseURL: URL
    let token: String?
    private let session: URLSession
    var timeout: TimeInterval?
    var idempotencyKey: String?

    func withTimeout(_ seconds: TimeInterval) -> APIClient { var copy = self; copy.timeout = seconds; return copy }
    func identified(by key: String) -> APIClient { var copy = self; copy.idempotencyKey = key; return copy }

    init(baseURL: URL, token: String? = nil, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.token = token
        self.session = session
    }

    private func makeRequest(_ path: String, method: String = "GET", body: Data? = nil,
                             contentType: String = "application/json", revision: Int? = nil,
                             query: [URLQueryItem] = [], timeout: TimeInterval = 25) -> URLRequest {
        var components = URLComponents(url: baseURL.appendingPathComponent("api/v1/" + path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.timeoutInterval = self.timeout ?? timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = body
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        if method != "GET", let idempotencyKey { request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key") }
        if let revision { request.setValue("\"\(revision)\"", forHTTPHeaderField: "If-Match") }
        return request
    }

    private func request<T: Decodable>(_ path: String, method: String = "GET", body: Data? = nil,
                                       contentType: String = "application/json", revision: Int? = nil,
                                       query: [URLQueryItem] = [], timeout: TimeInterval = 25) async throws -> T {
        let request = makeRequest(path, method: method, body: body, contentType: contentType, revision: revision,
                                  query: query, timeout: timeout)
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request, delegate: NoRedirect()) }
        catch is CancellationError { throw CancellationError() }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch { throw APIError.connection }
        return try Self.decode(data, response)
    }

    /// Convierte la respuesta del servidor en el tipo esperado o en un `APIError` con mensaje en español.
    static func decode<T: Decodable>(_ data: Data, _ response: URLResponse) throws -> T {
        guard let http = response as? HTTPURLResponse else { throw APIError.incompatible }
        let problem = try? JSON.decoder.decode(APIErrorBody.self, from: data)
        switch http.statusCode {
        case 200..<300: break
        case 401:
            if problem?.error.code == "invalid_credentials" { throw APIError.validation(problem?.error.message ?? "Contraseña incorrecta.") }
            throw APIError.unauthorized
        case 409, 412: throw APIError.conflict(problem?.error.message ?? "El registro cambió.")
        case 429: throw APIError.server(problem?.error.message ?? "El servidor está ocupado. Se intentará después.")
        case 400..<500: throw APIError.validation(problem?.error.message ?? "Revisa los datos (\(http.statusCode)).")
        case 502 where problem?.error.code == "ai_error": throw APIError.ai(problem?.error.message ?? "Gemini no respondió.")
        default: throw APIError.server(problem?.error.message ?? "El servidor respondió con un error (\(http.statusCode)).")
        }
        do { return try JSON.decoder.decode(T.self, from: data) }
        catch { throw APIError.incompatible }
    }

    /// Cualquier respuesta HTTP cuenta; nunca se siguen redirecciones ni se usa la caché.
    func reachable() async -> Bool {
        var request = URLRequest(url: baseURL.appendingPathComponent("login"))
        request.timeoutInterval = timeout ?? 5
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return (try? await session.data(for: request, delegate: NoRedirect()).1) is HTTPURLResponse
    }

    // Sesión
    func login(password: String, deviceName: String) async throws -> SessionResponse {
        try await request("session", method: "POST", body: JSON.encoder.encode(LoginInput(password: password, deviceName: deviceName)))
    }
    func logout() async throws { let _: OK = try await request("session", method: "DELETE") }
    func status() async throws -> ServerStatus { try await request("status") }

    // Registros
    func entries(day: String) async throws -> [Entry] {
        let page: EntryPage = try await request("entries", query: [URLQueryItem(name: "date", value: day)])
        return page.items
    }
    func changes(since cursor: Int) async throws -> EntryPage {
        try await request("entries", query: [URLQueryItem(name: "since", value: String(cursor))])
    }
    func create(_ input: EntryInput) async throws -> Entry {
        try await identified(by: idempotencyKey ?? input.uid).request("entries", method: "POST", body: JSON.encoder.encode(input))
    }
    func update(_ input: EntryInput, revision: Int) async throws -> Entry {
        try await request("entries/\(input.uid)", method: "PATCH", body: JSON.encoder.encode(input), revision: revision)
    }
    func delete(uid: String, revision: Int) async throws -> Entry {
        try await request("entries/\(uid)", method: "DELETE", revision: revision)
    }
    func frequent() async throws -> [FrequentItem] {
        let page: Items<FrequentItem> = try await request("frequent")
        return page.items
    }

    // Estimación (Gemini o tabla local de bebidas)
    func estimate(text: String, meal: Meal?, kind: EntryKind?) async throws -> Proposal {
        try await request("estimate", method: "POST", body: JSON.encoder.encode(EstimateText(text: text, meal: meal?.rawValue, kind: kind?.rawValue)), timeout: 90)
    }
    func estimate(photo: Data, text: String, meal: Meal?, kind: EntryKind?) async throws -> Proposal {
        let (body, contentType) = Self.multipart(photo: photo, text: text, meal: meal, kind: kind)
        return try await request("estimate", method: "POST", body: body, contentType: contentType, timeout: 90)
    }
    /// Petición de estimación lista para una sesión en segundo plano: el cuerpo va aparte (se sube desde un archivo).
    func estimateRequest(photo: Data?, text: String, meal: Meal?, kind: EntryKind?) throws -> (request: URLRequest, body: Data) {
        let (body, contentType) = try photo.map { Self.multipart(photo: $0, text: text, meal: meal, kind: kind) }
            ?? (JSON.encoder.encode(EstimateText(text: text, meal: meal?.rawValue, kind: kind?.rawValue)), "application/json")
        var request = makeRequest("estimate", method: "POST", body: nil, timeout: 120)
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        return (request, body)
    }
    private static func multipart(photo: Data, text: String, meal: Meal?, kind: EntryKind?) -> (Data, String) {
        let boundary = "nutrilin-" + UUID().uuidString
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        if !text.isEmpty { field("text", text) }
        if let meal { field("meal", meal.rawValue) }
        if let kind { field("kind", kind.rawValue) }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"photo\"; filename=\"comida.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
        body.append(photo)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return (body, "multipart/form-data; boundary=\(boundary)")
    }

    // Salud y resúmenes
    func upload(health days: [HealthDay]) async throws -> Int {
        var total = 0
        for start in stride(from: 0, to: days.count, by: 200) {
            let chunk = Array(days[start..<min(start + 200, days.count)])
            let saved: Saved = try await request("health/days", method: "PUT", body: JSON.encoder.encode(HealthUpload(days: chunk)))
            total += saved.saved
        }
        return total
    }
    func summary(_ period: Period, day: String? = nil) async throws -> Summary {
        var query = [URLQueryItem(name: "period", value: period.rawValue)]
        if let day { query.append(URLQueryItem(name: "date", value: day)) }
        return try await request("summary", query: query)
    }
    func ask(_ question: String, history: [ChatMessage]) async throws -> AssistantAnswer {
        let turns = history.suffix(6).map { Turn(role: $0.role.rawValue, text: $0.text) }
        return try await request("assistant", method: "POST", body: JSON.encoder.encode(Question(question: question, history: turns)), timeout: 90)
    }
    func photoURL(_ id: String) -> URL { baseURL.appendingPathComponent("api/v1/photos/\(id)") }
    func photo(_ id: String) async throws -> Data {
        var request = URLRequest(url: photoURL(id))
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw APIError.server("La foto ya no está en el servidor.") }
        return data
    }
}
