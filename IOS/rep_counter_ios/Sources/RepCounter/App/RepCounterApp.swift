// Rep counter: connects to the XIAO nRF52840 Sense over BLE, organizes the
// workout in routines, and keeps the history on the Rep Counter API.
// SwiftUI port of the Flutter app in rep_counter_app/.

import SwiftUI

enum AppConfig {
    /// Base URL of the Rep Counter API (Info.plist APIBaseURL).
    static var apiBaseURL: String {
        (Bundle.main.object(forInfoDictionaryKey: "APIBaseURL") as? String ?? "").trimmed
    }

    /// Use the fake sensor instead of Bluetooth (testing without the board).
    static var simulateSensor: Bool {
        Bundle.main.object(forInfoDictionaryKey: "SensorSimulated") as? Bool ?? false
    }

    /// Why the build cannot run, or nil if the configuration is usable.
    static func problem(_ baseUrl: String, release: Bool) -> String? {
        if baseUrl.isEmpty {
            return "Falta APIBaseURL. Agrégala en Info.plist."
        }
        guard let url = URL(string: baseUrl), let scheme = url.scheme, let host = url.host, !host.isEmpty else {
            return "APIBaseURL no es una URL válida: \(baseUrl)"
        }
        if release && scheme != "https" {
            return "En producción APIBaseURL debe usar https: \(baseUrl)"
        }
        return nil
    }
}

/// The app's long-lived services.
@MainActor
final class AppServices {
    let api: ApiClient
    let catalog: CatalogStore
    /// The user's repository and, for a trainer, the clients'.
    let repositories: RepositoryHub
    let auth: AuthController
    let settings: SettingsController
    let sensor: SensorService
    /// Trainer mode and the user's trainers.
    let trainer: TrainerController
    /// The workouts in progress, one per person at most.
    let workouts: WorkoutCenter

    init(baseUrl: String) {
        api = ApiClient(baseUrl: baseUrl, tokens: KeychainTokenStore())
        let store = FileLocalStore()
        catalog = CatalogStore(api: api, store: store)
        repositories = RepositoryHub(api: api, store: store, catalog: catalog)
        auth = AuthController(api: api)
        settings = SettingsController()
        sensor = SensorService(simulated: AppConfig.simulateSensor)
        trainer = TrainerController(api: api, repositories: repositories)
        workouts = WorkoutCenter(repositories: repositories, sensor: sensor, settings: settings, trainer: trainer)
    }

    func load() {
        catalog.load()
        auth.load()
        settings.load()
        // The repositories follow the signed-in user: their data loads on sign
        // in, and on sign out or an expired session nothing of theirs stays on
        // screen.
        // Not a trainer: no client's repository opens (the server would
        // answer "not found" for clients without the app that stay).
        repositories.setClientsPaused(auth.user?.isTrainer != true, for: nil)
        repositories.switchUser(auth.user?.id)
        trainer.switchUser(auth.user?.id)
        auth.onProfileChanged = { [weak self] profile in
            self?.repositories.setClientsPaused(!profile.isTrainer, for: profile.id)
        }
        if let code = TrainerController.launchCode { trainer.receiveInviteCode(code) }
        TrainerController.launchCode = nil
        if let code = TrainerController.launchClaim { trainer.receiveClaimCode(code) }
        TrainerController.launchClaim = nil
        auth.onUserChanged = { [weak self] id in
            self?.repositories.switchUser(id)
            self?.trainer.switchUser(id)
        }
        repositories.onRefused = { showMessage($0) }
        repositories.onClientGone = { [weak self] client in
            // Settled by RootView once nothing is recorded for the client.
            self?.trainer.clientGone(client)
        }
        repositories.onClientMoved = { [weak self] old, new in
            // A client without the app claimed their data: moved by RootView
            // once nothing is recorded for them.
            self?.trainer.clientMoved(old, to: new)
        }
    }
}

@main
struct RepCounterApp: App {
    init() {
        FontRegistry.registerAll()
    }

    var body: some Scene {
        WindowGroup {
            AppEntry()
        }
    }
}

private struct AppEntry: View {
    @State private var services: AppServices?
    @State private var problem: String?

    var body: some View {
        Group {
            if let problem {
                // A build without a server address must say so instead of
                // failing on every screen with network errors.
                Text(problem)
                    .font(.text(16))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(AppColors.light.ink)
                    .padding(kGutter)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppColors.light.bg.ignoresSafeArea())
            } else if let services {
                RootView(services: services)
            } else {
                Color.clear
            }
        }
        .onOpenURL { url in
            // repcounter://claim/{code}: history a trainer recorded for the
            // user. Kept like invitations.
            if let code = TrainerController.claimCode(from: url) {
                if let services {
                    services.trainer.receiveClaimCode(code)
                } else {
                    TrainerController.launchClaim = code
                }
                return
            }
            // repcounter://invite/{code}. Before the app is ready, kept for
            // when it is.
            guard let code = TrainerController.inviteCode(from: url) else { return }
            if let services {
                services.trainer.receiveInviteCode(code)
            } else {
                TrainerController.launchCode = code
            }
        }
        .task {
            guard services == nil, problem == nil else { return }
            #if DEBUG
            let release = false
            #else
            let release = true
            #endif
            let base = AppConfig.apiBaseURL
            if let issue = AppConfig.problem(base, release: release) {
                problem = issue
                return
            }
            let loaded = AppServices(baseUrl: base)
            loaded.load()
            Router.shared.root = loaded.auth.signedIn ? .connection : .login
            services = loaded
            if loaded.auth.signedIn { await loaded.auth.refreshProfile() }
        }
    }
}

struct RootView: View {
    let services: AppServices
    @Bindable private var router = Router.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let colors = services.settings.theme.colors(dark: services.settings.darkMode)
        ZStack {
            colors.bg.ignoresSafeArea()
            NavigationStack(path: $router.path) {
                rootScreen
                    .screen()
                    .navigationDestination(for: Route.self) { route in
                        RouteScreen(route: route).screen()
                    }
            }
            .id(router.root)
            OverlayHost()
        }
        .environment(\.colors, colors)
        // The user's own repository. Screens of a client's data get that
        // client's instead (see RouteScreen).
        .environment(services.repositories.me)
        .environment(services.repositories)
        .environment(services.catalog)
        .environment(services.auth)
        .environment(services.settings)
        .environment(services.sensor)
        .environment(services.trainer)
        .environment(services.workouts)
        .preferredColorScheme(colors.isDark && !router.limeScreen ? .dark : .light)
        .tint(colors.ink)
        .onChange(of: services.auth.signedIn) { wasSignedIn, signedIn in
            // Back to the login screen whenever the session ends: signing out,
            // or the server rejecting the session (password changed elsewhere,
            // token stolen).
            if wasSignedIn && !signedIn {
                // Signing out ends them first (see SettingsScreen); an expired
                // session leaves nowhere to save them.
                services.workouts.discardAll()
                router.reset(to: .login)
            }
            if signedIn { Task { await services.trainer.refreshTrainers() } }
            offerCodes()
        }
        .onChange(of: services.trainer.pendingCode) { _, _ in offerCodes() }
        .onChange(of: services.trainer.pendingClaim) { _, _ in offerCodes() }
        .onChange(of: router.root) { _, _ in offerCodes() }
        .onChange(of: services.trainer.goneClients) { _, _ in settleGone() }
        .onChange(of: services.trainer.movedClients) { _, _ in settleGone() }
        .onChange(of: router.path) { _, _ in settleGone() }
        // A workout that ended in the background can free its client too.
        .onChange(of: services.workouts.workouts.map(\.id)) { _, _ in settleGone() }
        .task {
            offerCodes()
            if services.auth.signedIn { await services.trainer.refreshTrainers() }
        }
        .onChange(of: scenePhase) { old, phase in
            // Coming back to the app is the natural moment to catch up: changes
            // from another phone, or uploads that waited for signal.
            if phase == .active && old == .background && services.auth.signedIn {
                Task {
                    await services.repositories.syncAll()
                    await services.auth.refreshProfile()
                    await services.trainer.refreshTrainers()
                }
            }
        }
    }

    /// A claim (history a trainer recorded for the user) and an invitation
    /// from a link, one after the other (see offerPendingCodes).
    private func offerCodes() {
        offerPendingCodes(trainer: services.trainer, auth: services.auth)
    }

    private func settleGone() {
        settleGoneClients(trainer: services.trainer, repositories: services.repositories,
                          workouts: services.workouts, user: services.auth.user)
        settleMovedClients(trainer: services.trainer, repositories: services.repositories, workouts: services.workouts)
    }

    @ViewBuilder
    private var rootScreen: some View {
        switch router.root {
        case .loading: Color.clear
        case .login: LoginScreen()
        case .connection: ConnectionScreen(popOnConnect: false, then: nil)
        case .home: HomeShell()
        }
    }
}

struct RouteScreen: View {
    let route: Route
    @Environment(RepositoryHub.self) private var repositories

    var body: some View {
        // A screen about a client's data reads and writes that client's
        // repository; the rest, the user's own. If the repository changes
        // (signed in again), the screen starts over with the new one instead
        // of keeping one that no longer saves.
        let repository = repositories.repository(for: route.client)
        destination
            .environment(repository)
            .id(ObjectIdentifier(repository))
            // Whose account this is, on every screen of a client's, so the
            // trainer never records a workout in the wrong one.
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    if let client = route.client, !route.isClientHome { ClientBanner(client: client) }
                    // The way back to the workouts in progress.
                    if route.showsWorkoutsPill { ActiveWorkoutsPill().padding(.bottom, 4) }
                }
            }
    }

    @ViewBuilder
    private var destination: some View {
        switch route {
        case .register: RegisterScreen()
        case .connection(let then): ConnectionScreen(popOnConnect: true, then: then)
        case .settings: SettingsScreen()
        case .routineDetail(let id, _): RoutineDetailScreen(routineId: id)
        case .routineEditor(let routine, _): RoutineEditorScreen(routine: routine, route: route)
        case .routineLibrary: RoutineLibraryScreen()
        case .libraryProgram(let id, _): LibraryProgramScreen(programId: id)
        case .exerciseDetail(let exercise, let options, _):
            ExerciseDetailScreen(exercise: exercise, options: options)
        case .picker(let request): ExercisePickerScreen(request: request)
        case .workout(let spec): WorkoutFlowScreen(spec: spec, route: route)
        case .summary(let session, let justFinished, _):
            SummaryScreen(session: session, justFinished: justFinished, route: route)
        case .manualSession: ManualSessionScreen(route: route)
        case .progress(let exercise, _): ProgressScreen(exercise: exercise)
        case .routineProgress(let id, _): RoutineProgressScreen(routineId: id)
        case .devPanel: DevPanelScreen()
        case .devCapture(let id): DevCaptureScreen(captureId: id)
        case .clientDetail: ClientDetailScreen()
        case .invitations: InvitationsScreen()
        case .clientAccess: ClientAccessScreen()
        }
    }
}
