import SwiftUI
import BackgroundTasks

@main
struct NutrilinApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var state = AppState()
    @Environment(\.scenePhase) private var phase

    init() {
        // Los botones de la Live Activity se ejecutan aquí, aunque la app esté en segundo plano.
        EstimateActions.handler = { action in await EstimateCenter.shared.perform(action) }
        _ = EstimateCenter.shared
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(state)
                .onOpenURL { url in
                    // nutrilin://registrar  ·  nutrilin://registrar?camara=1  (widget y Atajos)
                    // nutrilin://estimacion  ·  nutrilin://estimacion?responder=1  (Live Activity)
                    guard url.scheme == "nutrilin", state.isLoggedIn else { return }
                    if url.host == "registrar" {
                        state.reviewEstimate = false
                        state.openCamera = url.query?.contains("camara=1") == true
                        state.showLog = true
                    } else if url.host == "estimacion" {
                        state.reviewEstimate = true
                        state.openCamera = false
                        state.focusAnswer = url.query?.contains("responder=1") == true
                        state.showLog = true
                    }
                }
                .sheet(isPresented: $state.showLogin) { LoginView().environmentObject(state) }
                .task(id: phase) {
                    guard phase == .active else { return }
                    if state.isLoggedIn { await state.sync() }
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(60)) } catch { return }
                        if state.isLoggedIn && (!state.serverReachable || Outbox.load().contains(where: { $0.answer == nil })) {
                            await state.sync()
                        }
                    }
                }
                .onChange(of: phase) { _, newPhase in
                    if newPhase == .background { BackgroundSync.schedule() }
                }
        }
    }
}

/// iOS despierta la app cuando termina la consulta en segundo plano de una estimación.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: BackgroundSync.identifier, using: .main) { task in
            BackgroundSync.schedule()
            let work = Task { @MainActor in
                let state = AppState(monitorNetwork: false)
                await state.sync(background: true)
                BackgroundSync.schedule()
                task.setTaskCompleted(success: state.serverReachable && !state.needsLogin && !Task.isCancelled)
            }
            task.expirationHandler = { work.cancel() }
        }
        return true
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == EstimateCenter.sessionID else { return completionHandler() }
        EstimateCenter.shared.backgroundCompletion = completionHandler
    }
}

struct RootView: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        if state.isLoggedIn {
            TabView {
                Tab("Hoy", systemImage: "fork.knife.circle") { TodayView() }
                Tab("Resúmenes", systemImage: "chart.bar.xaxis") { SummaryView() }
                Tab("Asistente", systemImage: "bubble.left.and.text.bubble.right") { AssistantView() }
                Tab("Ajustes", systemImage: "gearshape") { SettingsView() }
            }
            .sheet(isPresented: $state.showLog) { LogView(startWithCamera: state.openCamera, resumeEstimate: state.reviewEstimate) }
        } else {
            LoginView()
        }
    }
}

struct LoginView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var state: AppState
    @State private var server = UserDefaults.standard.string(forKey: "serverURL") ?? ServerAddress.suggested
    @State private var password = ""
    @State private var isWorking = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Image(systemName: "leaf.circle.fill").font(.system(size: 44)).foregroundStyle(.tint)
                        Text("Nutrilin").font(.largeTitle.bold())
                        Text("Registro de comidas, bebidas y Apple Salud en tu servidor.").foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                }
                Section {
                    TextField(ServerAddress.suggested, text: $server)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Contraseña", text: $password).textContentType(.password)
                } header: { Text("Servidor") } footer: {
                    Text("Necesitas Tailscale activo en el iPhone. Usa la contraseña de tu servidor; si lo compartes con Organizador, es la misma.")
                }
                if let message = error ?? state.loginMessage {
                    Section { Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                }
                Section {
                    Button {
                        Task {
                            isWorking = true; defer { isWorking = false }
                            do {
                                try await state.login(server: server, password: password)
                                UserDefaults.standard.set(server, forKey: "serverURL")
                                password = ""
                                dismiss()
                            } catch { self.error = error.localizedDescription }
                        }
                    } label: {
                        HStack { Spacer(); if isWorking { ProgressView() } else { Text("Entrar").bold() }; Spacer() }
                    }
                    .disabled(password.isEmpty || isWorking)
                }
                Section {
                    Button {
                        Task {
                            isWorking = true; defer { isWorking = false }
                            // Cuenta pública de la demo en Render: datos ficticios que se reinician cada 6 horas.
                            do { try await state.login(server: "https://nutrilin-demo.onrender.com", password: "demo1234"); dismiss() }
                            catch { self.error = error.localizedDescription }
                        }
                    } label: {
                        HStack { Spacer(); Text("Probar demo"); Spacer() }
                    }
                    .disabled(isWorking)
                } footer: {
                    Text("Entra a un servidor de prueba con datos ficticios, sin contraseña ni Tailscale. Si estaba dormido tarda cerca de un minuto; si falla, vuelve a intentarlo.")
                }
            }
        }
    }
}
