// Trainer mode: the Clientes tab and the screen of one client.
//
// A client's screens get the client's repository (see RouteScreen), so the
// routines, history and progress shown here are the existing views working
// on the client's data, and a workout started here is recorded in the
// client's account.

import SwiftUI

// MARK: - Shared pieces

/// "Entrenando a Ana", on top of every screen of a client's data. If the
/// link ends meanwhile, it says the workout will not reach the client.
struct ClientBanner: View {
    let client: ClientRef
    @Environment(TrainerController.self) private var trainer
    @Environment(\.colors) private var c

    var body: some View {
        let gone = trainer.isGone(client)
        HStack(spacing: 6) {
            AppIcon(gone ? .warning : .people, size: 16, color: gone ? c.amber : c.selectInk, strokeWidth: 2)
            Text(gone
                ? "\(client.name) ya no es tu cliente; este entrenamiento no se podrá subir a su cuenta"
                : "Entrenando a \(client.name)")
                .font(.text(13, .semibold))
                .foregroundStyle(gone ? c.amber : c.selectInk)
                .lineLimit(gone ? 3 : 1)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .frame(minHeight: 28)
        .background(gone ? c.amberTint : c.select, in: Capsule())
        .overlay(Capsule().strokeBorder(gone ? .clear : c.selectEdge ?? .clear, lineWidth: 1))
        .padding(.horizontal, kGutter)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Small label at the end of a row: "Asignada por ti", "De tu entrenador".
struct TagPill: View {
    let text: String
    @Environment(\.colors) private var c

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.text(12, .medium))
            .foregroundStyle(c.ink2)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(c.fill, in: Capsule())
    }
}

/// Who a routine belongs to, when it matters: a trainer's routine in the
/// user's list, or, for a trainer, the client's routines.
@MainActor
func routineOwnerTag(_ routine: Routine, in repo: GymRepository, trainer: TrainerController) -> String? {
    if let client = repo.client {
        // A client without the app: every routine is the trainer's anyway.
        if trainer.canManage(routine, in: repo) { return trainer.isManaged(client) ? nil : "Asignada por ti" }
        return "Del cliente"
    }
    return trainer.isFromTrainer(routine, in: repo) ? "De tu entrenador" : nil
}

/// The same, explained on the routine's screen.
@MainActor
func routineOwnerNote(_ routine: Routine, in repo: GymRepository, trainer: TrainerController) -> String? {
    if let client = repo.client {
        return trainer.canManage(routine, in: repo)
            ? nil
            : "Es una rutina de \(client.name): puedes entrenarla, pero solo \(client.name) puede cambiarla."
    }
    return trainer.isFromTrainer(routine, in: repo)
        ? "Te la asignó tu entrenador: solo tu entrenador puede cambiarla. Duplícala si quieres tu propia versión."
        : nil
}

/// "hoy", "ayer", "hace 3 días", "4 oct".
func formatRelativeDay(_ d: Date, now: Date = Date()) -> String {
    let calendar = Calendar.current
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: d),
                                       to: calendar.startOfDay(for: now)).day ?? 0
    switch days {
    case ..<1: return "hoy"
    case 1: return "ayer"
    case 2..<7: return "hace \(days) días"
    default: return formatShortDate(d)
    }
}

// MARK: - A link that ends

/// Clients being settled right now (their dialog is on screen).
@MainActor private var settlingClients: Set<String> = []

/// Something is being recorded for `client`: a workout in progress (on
/// screen or in the background), its summary before "Listo", or a session
/// typed by hand. Those stay until finished.
@MainActor
func recordingFor(_ client: ClientRef, workouts: WorkoutCenter) -> Bool {
    if workouts.workout(for: client) != nil { return true }
    return Router.shared.path.contains { route in
        switch route {
        case .workout(let spec): spec.client == client
        case .summary(_, let justFinished, let c): justFinished && c == client
        case .manualSession(let c): c == client
        default: false
        }
    }
}

/// Settles every client whose link ended and that nothing is being
/// recorded for anymore: leaves their screens, offers to keep the sessions
/// that never reached their account, and deletes this phone's copy. Called
/// whenever a link ends and whenever the screens change.
@MainActor
func settleGoneClients(trainer: TrainerController, repositories: RepositoryHub, workouts: WorkoutCenter,
                       user: UserProfile?) {
    for client in trainer.goneClients
    where !settlingClients.contains(client.id) && !recordingFor(client, workouts: workouts) {
        settlingClients.insert(client.id)
        Task {
            await settle(client, trainer: trainer, repositories: repositories, user: user)
            settlingClients.remove(client.id)
        }
    }
}

@MainActor
private func settle(_ client: ClientRef, trainer: TrainerController, repositories: RepositoryHub,
                    user: UserProfile?) async {
    let router = Router.shared
    if let first = router.path.firstIndex(where: { $0.client == client }) {
        for route in router.path[first...] { router.blocked.remove(route) }
        router.path = Array(router.path.prefix(first))
    }
    if router.path.isEmpty && router.root == .home {
        router.homeTab = HomeTab.visible(for: user).contains(.clients) ? .clients : .routines
    }
    let repo = repositories.repository(for: client)
    let sessions = repo.client == client ? repo.unsyncedSessions() : []
    let others = max(0, repo.pendingChanges - sessions.count)
    var outcome = ""
    if !sessions.isEmpty {
        let n = sessions.count
        let keep = await askKeepClientSessions(
            title: "Ya no entrenas a \(client.name)",
            message: "El vínculo terminó y \(n) \(plural(n, "entrenamiento", "entrenamientos")) que "
                + "registraste no \(plural(n, "alcanzó", "alcanzaron")) a subir a su cuenta. "
                + "Puedes guardarlos en tu historial."
        )
        if keep {
            moveToMyHistory(sessions, from: client, into: repositories.me)
            outcome = " \(plural(n, "Se guardó", "Se guardaron")) \(n) \(plural(n, "entrenamiento", "entrenamientos")) "
                + "en tu historial."
        } else {
            outcome = " Se \(plural(n, "descartó", "descartaron")) \(n) "
                + "\(plural(n, "entrenamiento", "entrenamientos")) sin subir."
        }
    }
    if others > 0 {
        outcome += " Se \(plural(others, "descartó", "descartaron")) \(others) "
            + "\(plural(others, "cambio", "cambios")) sin subir."
    }
    repositories.forgetClient(client)
    trainer.clientSettled(client)
    showMessage("Ya no entrenas a \(client.name): el vínculo terminó y sus datos quedan en su cuenta." + outcome)
}

/// "Guardar en mi historial" or "Descartar". Closing the dialog keeps them:
/// nothing is lost without saying so.
@MainActor
func askKeepClientSessions(title: String, message: String) async -> Bool {
    let keep: Bool? = await OverlayCenter.shared.dialog { finish in
        AnyView(AppDialog(title: title, stacked: true) {
            Text(message)
                .font(.text(15))
                .modifier(InkColor(\.ink2))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        } actions: {
            PrimaryButton("Guardar en mi historial", height: 44) { finish(true) }
            DestructiveButton("Descartar", height: 44) { finish(false) }
        })
    }
    return keep ?? true
}

/// Copies sessions recorded for a client into the user's own history, as
/// free workouts named after the client (the routine is the client's).
@MainActor
func moveToMyHistory(_ sessions: [WorkoutSession], from client: ClientRef, into me: GymRepository) {
    for session in sessions where !session.sets.isEmpty {
        let copy = WorkoutSession(
            id: newId(), routineId: nil, title: String("\(client.name) · \(session.title)".prefix(100)),
            startedAt: session.startedAt, endedAt: session.endedAt, sets: session.sets
        )
        me.saveSession(copy)
        me.commitSession(copy.id)
    }
}

// MARK: - Clientes

struct ClientsTab: View {
    @Environment(TrainerController.self) private var trainer
    @Environment(\.colors) private var c

    var body: some View {
        VStack(spacing: 0) {
            TabHeader(title: "Clientes") {
                if trainer.clients?.isEmpty != true {
                    TextAction(label: "Agregar", colorKey: \.ink, weight: .semibold, size: 17) {
                        addClient(trainer: trainer)
                    }
                    .accessibilityLabel("Agregar un cliente")
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) { content }
                    .padding(EdgeInsets(top: 8, leading: kGutter, bottom: 24, trailing: kGutter))
            }
            .refreshable { await trainer.refreshClients() }
            .contentMargins(.bottom, kTabBarInset, for: .scrollContent)
        }
        .task { await trainer.refreshClients() }
        .onChange(of: Router.shared.homeTab) { _, tab in
            if tab == .clients { Task { await trainer.refreshClients() } }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let problem = trainer.clientsProblem {
            NoteBox(trainer.clients == nil ? problem : "\(problem) Ves la última lista guardada.",
                    kind: .warning, icon: .warning)
                .padding(.bottom, 16)
        }
        if let clients = trainer.clients {
            if clients.isEmpty {
                empty
            } else {
                ListCard {
                    ForEach(Array(clients.enumerated()), id: \.element.id) { i, client in
                        if i > 0 { RowDivider() }
                        ListRow(client.name, subtitle: subtitle(client), semibold: true, chevron: true,
                                action: { Router.shared.push(.clientDetail(client.ref)) }) {
                            if client.managed { NoAppBadge() }
                        }
                    }
                }
            }
        } else if trainer.loadingClients {
            NoteBox("Cargando tus clientes…")
        }
    }

    private func subtitle(_ client: ClientSummary) -> String {
        let n = client.sessionsThisWeek
        let last = client.lastSessionAt.map { "Última sesión \(formatRelativeDay($0))" } ?? "Sin sesiones"
        return "\(last) · \(n) esta semana"
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Todavía no tienes clientes")
                    .font(.text(20, .semibold))
                    .foregroundStyle(c.ink)
                Text("Invita a alguien con un código. Al aceptarlo podrás registrar sus entrenamientos, "
                    + "ver su progreso y asignarle rutinas. Si no usa la app, créalo solo con su nombre.")
                    .font(.text(15))
                    .foregroundStyle(c.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PrimaryButton("Invitar a alguien con la app") { Router.shared.push(.invitations) }
            SecondaryButton("Crear cliente sin app") { addClientWithoutApp(trainer: trainer) }
        }
        .padding(.top, 8)
    }
}

// MARK: - A client

struct ClientDetailScreen: View {
    private enum Section: Hashable {
        case routines, history, progress

        var label: String {
            switch self {
            case .routines: "Rutinas"
            case .history: "Historial"
            case .progress: "Progreso"
            }
        }
    }

    @Environment(GymRepository.self) private var repo
    @Environment(RepositoryHub.self) private var repositories
    @Environment(TrainerController.self) private var trainer
    @Environment(SensorService.self) private var sensor
    @Environment(WorkoutCenter.self) private var workouts
    @Environment(\.colors) private var c
    @State private var section = Section.routines
    @State private var assigning = false

    private var client: ClientRef { repo.client ?? ClientRef(id: "", name: "") }

    /// Before the first sync the server's numbers; then this phone's, which
    /// include what was recorded offline.
    private var weekCount: Int {
        if repo.lastSyncedAt == nil && repo.sessions.isEmpty {
            return trainer.client(client.id)?.sessionsThisWeek ?? 0
        }
        var calendar = Calendar.current
        calendar.firstWeekday = 2 // Monday, as the server counts.
        guard let week = calendar.dateInterval(of: .weekOfYear, for: Date()) else { return 0 }
        return repo.sessions.filter { week.contains($0.startedAt) }.count
    }

    private var lastSession: Date? {
        repo.sessions.first?.startedAt ?? trainer.client(client.id)?.lastSessionAt
    }

    /// The trainer's own routines first, then the client's.
    private var routines: [Routine] {
        let mine = repo.routines.filter { trainer.canManage($0, in: repo) }
        return mine + repo.routines.filter { !trainer.canManage($0, in: repo) }
    }

    var body: some View {
        let summary = trainer.client(client.id)
        VStack(spacing: 0) {
            BackHeader()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ScreenTitle(summary?.name ?? client.name, subtitle: summary?.linkedAt.map {
                        "Cliente desde el \(formatShortDate($0))"
                    })
                    if summary?.managed == true { NoAppBadge() }
                    HStack(spacing: 12) {
                        StatTile(label: "Esta semana", value: "\(weekCount)",
                                 unit: plural(weekCount, "sesión", "sesiones"))
                            .frame(maxWidth: .infinity)
                        StatTile(label: "Última sesión", value: lastSession.map { formatRelativeDay($0) } ?? "—")
                            .frame(maxWidth: .infinity)
                    }
                    syncNote
                    PrimaryButton("Entrenar", action: train)
                    TabSwitch(tabs: [Section.routines, .history, .progress], selected: section, label: \.label) {
                        section = $0
                    }
                    switch section {
                    case .routines: routineList
                    case .history: HistoryContent()
                    case .progress: ProgressContent()
                    }
                    if summary?.managed == true {
                        ManagedClientActions(client: client)
                            .padding(.top, 12)
                    } else {
                        ListCard {
                            ListRow("Desvincular a \(client.name)", icon: .close, titleColor: c.red, action: unlink)
                        }
                        .padding(.top, 12)
                    }
                }
                .padding(EdgeInsets(top: 8, leading: kGutter, bottom: 24, trailing: kGutter))
            }
            .refreshable {
                await repo.sync()
                await trainer.refreshClients()
            }
        }
    }

    @ViewBuilder
    private var syncNote: some View {
        if repo.lastSyncedAt == nil && repo.routines.isEmpty && repo.sessions.isEmpty {
            switch repo.syncStatus {
            case .syncing, .idle: NoteBox("Cargando los datos de \(client.name)…")
            case .offline, .error:
                NoteBox("No se pudieron cargar los datos de \(client.name). Revisa tu internet; se reintenta solo.",
                        kind: .warning, icon: .warning)
            }
        } else if repo.pendingChanges > 0 && repo.syncStatus != .syncing {
            let n = repo.pendingChanges
            NoteBox("\(n) \(plural(n, "cambio", "cambios")) sin subir a la cuenta de \(client.name). "
                + "Se suben solos cuando haya internet.", kind: .warning, icon: .cloud)
        }
    }

    private var routineList: some View {
        ListCard {
            ForEach(routines) { routine in
                ListRow(routine.name, subtitle: routineSubtitle(routine), semibold: true, chevron: true,
                        action: { Router.shared.push(.routineDetail(routine.id, client: client)) }) {
                    if let tag = routineOwnerTag(routine, in: repo, trainer: trainer) { TagPill(tag) }
                }
                RowDivider()
            }
            ListRow(assigning ? "Asignando…" : "Asignar una de mis rutinas", icon: .list,
                    action: assigning ? nil : assign)
            RowDivider(inset: 52)
            ListRow("Nueva rutina para \(client.name)", icon: .plus, action: {
                Router.shared.push(.routineEditor(nil, client: client))
            })
            RowDivider(inset: 52)
            ListRow("Biblioteca de rutinas", icon: .book, chevron: true, action: {
                Router.shared.push(.routineLibrary(client: client))
            })
        }
    }

    // MARK: Actions

    /// A routine of the client, or a free workout, recorded in the client's
    /// account. Goes through the sensor connection like the user's own.
    private func train() {
        let client = self.client
        let repo = self.repo
        let sensor = self.sensor
        let workouts = self.workouts
        Task {
            let choice: TrainChoice? = await OverlayCenter.shared.sheet { finish in
                AnyView(TrainSheet(name: client.name, routines: routines.filter { !$0.items.isEmpty },
                                   finish: finish))
            }
            switch choice {
            case .routine(let routine): startRoutine(routine, repo: repo, sensor: sensor, workouts: workouts)
            case .free:
                Router.shared.pickExercises(title: "Entrenamiento libre", single: true) { picked in
                    guard let exercise = picked.first else { return }
                    Router.shared.push(.exerciseDetail(exercise, client: client))
                }
            case nil: break
            }
        }
    }

    /// Copies one of the trainer's routines into the client's account.
    private func assign() {
        let client = self.client
        let mine = repositories.me.routines
        guard !mine.isEmpty else {
            showMessage("Todavía no tienes rutinas propias. Créalas en Rutinas o usa Nueva rutina aquí.")
            return
        }
        Task {
            let picked: Routine? = await OverlayCenter.shared.sheet { finish in
                AnyView(AssignSheet(name: client.name, routines: mine, finish: finish))
            }
            guard let picked else { return }
            assigning = true
            defer { assigning = false }
            do {
                _ = try await trainer.assign(picked, to: client)
                section = .routines
                showMessage("Asignaste \"\(picked.name)\" a \(client.name).")
            } catch {
                if !trainer.handleClientLost(error, client) {
                    showMessage(TrainerController.message(error))
                }
            }
        }
    }

    private func unlink() {
        let client = self.client
        Task {
            if repo.pendingChanges > 0 { await repo.sync() }
            let pending = repo.pendingChanges
            let lost = pending > 0
                ? " Hay \(pending) \(plural(pending, "cambio", "cambios")) sin subir que se perderán."
                : ""
            let ok = await confirm(
                title: "¿Desvincular a \(client.name)?",
                message: "Dejarás de ver sus datos y de registrar sus entrenamientos. Todo queda en su cuenta, "
                    + "también lo que registraste tú." + lost,
                confirmLabel: "Desvincular",
                destructive: true
            )
            guard ok else { return }
            do {
                try await trainer.unlink(client)
                Router.shared.popToFirst()
                Router.shared.homeTab = .clients
                showMessage("Desvinculaste a \(client.name).")
            } catch {
                showMessage(TrainerController.message(error))
            }
        }
    }
}

private enum TrainChoice {
    case routine(Routine)
    case free
}

/// "Entrenar a Ana": one of the client's routines, or a free workout.
private struct TrainSheet: View {
    let name: String
    let routines: [Routine]
    let finish: (TrainChoice?) -> Void
    @Environment(\.colors) private var c

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle("Entrenar a \(name)", subtitle: "Se guarda en la cuenta de \(name).")
            Spacer().frame(height: 16)
            HeightCap(height: 420) {
                ViewThatFits(in: .vertical) {
                    list
                    ScrollView { list }
                }
            }
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !routines.isEmpty {
                VStack(spacing: 0) {
                    ForEach(routines) { routine in
                        if routine.id != routines.first?.id { RowDivider() }
                        ListRow(routine.name, subtitle: routineSubtitle(routine), semibold: true, chevron: true,
                                action: { finish(.routine(routine)) })
                    }
                }
                .container(inSheet: true, clipped: true)
            }
            ListRow("Entrenamiento libre", subtitle: "Sin rutina. Eliges sobre la marcha.", icon: .dumbbell,
                    chevron: true, action: { finish(.free) })
                .container(inSheet: true, clipped: true)
        }
    }
}

/// The trainer's own routines, to give one to a client.
private struct AssignSheet: View {
    let name: String
    let routines: [Routine]
    let finish: (Routine?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle("Asignar a \(name)",
                       subtitle: "Recibe una copia. Tú puedes cambiarla después; \(name) puede verla y entrenarla.")
            Spacer().frame(height: 16)
            HeightCap(height: 420) {
                ViewThatFits(in: .vertical) {
                    list
                    ScrollView { list }
                }
            }
            Spacer().frame(height: 20)
            SecondaryButton("Cancelar", height: 56) { finish(nil) }
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            ForEach(routines) { routine in
                if routine.id != routines.first?.id { RowDivider() }
                ListRow(routine.name, subtitle: routineSubtitle(routine), semibold: true,
                        action: { finish(routine) })
            }
        }
        .container(inSheet: true, clipped: true)
    }
}
