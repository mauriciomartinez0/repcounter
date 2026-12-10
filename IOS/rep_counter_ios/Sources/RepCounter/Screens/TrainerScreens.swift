// Trainer mode: the Clientes tab and the screen of one client.
//
// A client's screens get the client's repository (see RouteScreen), so the
// routines, history and progress shown here are the existing views working
// on the client's data, and a workout started here is recorded in the
// client's account.

import SwiftUI

// MARK: - Shared pieces

/// "Entrenando a Ana", on top of every screen of a client's data.
struct ClientBanner: View {
    let name: String
    @Environment(\.colors) private var c

    var body: some View {
        HStack(spacing: 6) {
            AppIcon(.people, size: 16, color: c.selectInk, strokeWidth: 2)
            Text("Entrenando a \(name)")
                .font(.text(13, .semibold))
                .foregroundStyle(c.selectInk)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(c.select, in: Capsule())
        .overlay(Capsule().strokeBorder(c.selectEdge ?? .clear, lineWidth: 1))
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
    if repo.client != nil {
        return trainer.canManage(routine, in: repo) ? "Asignada por ti" : "Del cliente"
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

/// The link with `client` ended while the trainer was working on the
/// client's data: back to Clientes, and why.
@MainActor
func leaveClient(_ client: ClientRef, pending: Int) {
    let router = Router.shared
    if let first = router.path.firstIndex(where: { $0.client == client }) {
        for route in router.path[first...] { router.blocked.remove(route) }
        router.path = Array(router.path.prefix(first))
        if router.path.isEmpty && router.root == .home { router.homeTab = .clients }
    }
    let lost = pending > 0
        ? " Se descartaron \(pending) \(plural(pending, "cambio", "cambios")) que no alcanzaron a subir."
        : ""
    showMessage("Ya no entrenas a \(client.name): el vínculo terminó y sus datos quedan en su cuenta." + lost)
}

// MARK: - Clientes

struct ClientsTab: View {
    @Environment(TrainerController.self) private var trainer
    @Environment(\.colors) private var c

    var body: some View {
        VStack(spacing: 0) {
            TabHeader(title: "Clientes") {
                if trainer.clients?.isEmpty != true {
                    TextAction(label: "Invitar", colorKey: \.ink, weight: .semibold, size: 17) {
                        Router.shared.push(.invitations)
                    }
                    .accessibilityLabel("Invitar a un cliente")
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
                                action: { Router.shared.push(.clientDetail(client.ref)) })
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
                    + "ver su progreso y asignarle rutinas.")
                    .font(.text(15))
                    .foregroundStyle(c.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PrimaryButton("Invitar cliente") { Router.shared.push(.invitations) }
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
                    ScreenTitle(client.name, subtitle: summary?.linkedAt.map {
                        "Cliente desde el \(formatShortDate($0))"
                    })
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
                    ListCard {
                        ListRow("Desvincular a \(client.name)", icon: .close, titleColor: c.red, action: unlink)
                    }
                    .padding(.top, 12)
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
        Task {
            let choice: TrainChoice? = await OverlayCenter.shared.sheet { finish in
                AnyView(TrainSheet(name: client.name, routines: routines.filter { !$0.items.isEmpty },
                                   finish: finish))
            }
            switch choice {
            case .routine(let routine): startRoutine(routine, repo: repo, sensor: sensor)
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
                if let error = error as? ApiError, GymRepository.isClientGone(error) {
                    repositories.forgetClient(client)
                    trainer.clientUnlinked(client)
                    leaveClient(client, pending: 0)
                } else {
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
