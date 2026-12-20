import Foundation

/// Copia a Apple Salud los registros nuevos, editados o borrados desde la última vez (cursor del servidor).
/// La usan la app y los Atajos (que se ejecutan en el proceso de la app).
enum HealthSync {
    static let cursorKey = "entryCursor"

    /// Devuelve un aviso si Salud rechazó algún registro (por ejemplo, sin permiso de escritura).
    static func pull(client: APIClient) async throws -> String? {
        guard HealthService.shared.isAvailable else { return nil }
        var cursor = SharedStore.defaults.integer(forKey: cursorKey)
        var problem: String?
        while true {
            let page = try await client.changes(since: cursor)
            for entry in page.items {
                do { try await HealthService.shared.write(entry) }
                catch { problem = "Salud no aceptó algunos registros. Revisa los permisos de escritura de Nutrilin en Salud." }
            }
            cursor = page.cursor ?? cursor
            SharedStore.defaults.set(cursor, forKey: cursorKey)
            if page.hasMore != true { break }
        }
        return problem
    }
}
