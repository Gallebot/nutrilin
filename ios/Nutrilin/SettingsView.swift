import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Estado", value: state.serverReachable ? "Servidor alcanzable" : "Sin conexión con tu servidor")
                    LabeledContent("Pendientes", value: String(state.pending.filter { $0.answer == nil }.count))
                    if state.needsLogin { Button("Volver a iniciar sesión") { state.showLogin = true } }
                    LabeledContent("Dirección", value: state.server).font(.callout)
                    if let s = state.status {
                        LabeledContent("Fotos en el servidor", value: "\(s.photoHours) h")
                    }
                } header: { Text("Servidor") } footer: {
                    Text("Para sincronizar, el iPhone necesita alcanzar tu servidor (Tailscale activo). Sin él, todo se guarda en el iPhone.")
                }
                Section {
                    Button { Task { await state.connectHealth() } } label: { Label("Conectar Apple Salud", systemImage: "heart.text.square") }
                    Button { Task { await state.sync() } } label: {
                        HStack { Label("Sincronizar ahora", systemImage: "arrow.triangle.2.circlepath"); Spacer(); if state.isSyncing { ProgressView() } }
                    }.disabled(state.isSyncing)
                    if let last = state.lastSync {
                        LabeledContent("Última sincronización", value: last.formatted(date: .abbreviated, time: .shortened))
                    } else {
                        LabeledContent("Última sincronización", value: "Aún no se ha sincronizado")
                    }
                    if let message = state.syncMessage { Text(message).font(.caption).foregroundStyle(.orange) }
                } header: { Text("Apple Salud") } footer: {
                    Text("Nutrilin lee pasos, calorías activas y en reposo, ejercicio, sueño, frecuencia cardiaca en reposo y peso (incluidos los del Apple Watch), y escribe en Salud tus kcal, macros, bebidas alcohólicas, agua y peso. Puedes cambiar los permisos en Ajustes › Salud › Acceso a datos › Nutrilin.")
                }
                Section {
                    if let s = state.status {
                        LabeledContent("Clave de Gemini", value: s.aiConfigured ? "Configurada" : "Falta en el servidor")
                        LabeledContent("Fotos", value: s.estimateModel)
                        LabeledContent("Texto y asistente web", value: s.chatModel)
                        LabeledContent("Consultas hoy", value: "\(s.aiUsageToday.requests) · \(Num.kcal(s.aiUsageToday.promptTokens + s.aiUsageToday.outputTokens)) tokens")
                    } else {
                        Text("Se actualizará al conectar con tu servidor.").foregroundStyle(.secondary)
                    }
                } header: { Text("Gemini") } footer: {
                    Text("La clave vive solo en el servidor. Las bebidas comunes y los registros frecuentes no consumen consultas.")
                }
                Section {
                    ForEach(["«Registrar comida en Nutrilin»", "«Registrar bebida en Nutrilin»", "«Resumen de hoy en Nutrilin»",
                             "«Registrar agua en Nutrilin»", "«Registrar peso en Nutrilin»"], id: \.self) { Text($0) }
                } header: { Text("Siri y Atajos") } footer: {
                    Text("Búscalos en la app Atajos › Nutrilin. «Registrar comida» también acepta una foto, ideal para el botón de Acción.")
                }
                Section {
                    Button("Cerrar sesión", role: .destructive) { Task { await state.logout() } }
                }
            }
            .navigationTitle("Ajustes")
            .task { await state.loadStatus() }
        }
    }
}
