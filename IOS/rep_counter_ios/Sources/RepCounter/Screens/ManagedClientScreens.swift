// Clients without the app.
//
// Besides inviting someone who has the app, a trainer can create a client
// with just a name and record everything for them. Later the person can
// claim that history: the trainer gives them a code ("Darle acceso a la
// app") and they create their account with it, or add it to the account
// they already have. Once claimed the server answers 410 client_moved for
// the old id, and the client's pending changes move to the new one (see
// settleMovedClients).

import SwiftUI

// MARK: - Pieces

/// "Sin app": a client the trainer created, who does not use the app.
struct NoAppBadge: View {
    @Environment(\.colors) private var c

    var body: some View {
        Text("Sin app")
            .font(.text(12, .semibold))
            .foregroundStyle(c.selectInk)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(c.select, in: Capsule())
            .overlay(Capsule().strokeBorder(c.selectEdge ?? .clear, lineWidth: 1))
            .accessibilityLabel("Sin app")
    }
}

// MARK: - Adding a client

private enum AddClientChoice {
    case invite, create
}

/// "+" in Clientes: invite someone with the app, or create a client
/// without it.
@MainActor
func addClient(trainer: TrainerController) {
    Task {
        let choice: AddClientChoice? = await OverlayCenter.shared.sheet { finish in
            AnyView(AddClientSheet(finish: finish))
        }
        switch choice {
        case .invite: Router.shared.push(.invitations)
        case .create: await createClient(trainer: trainer)
        case nil: break
        }
    }
}

private struct AddClientSheet: View {
    let finish: (AddClientChoice?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle("Agregar cliente")
            Spacer().frame(height: 16)
            VStack(spacing: 12) {
                ListRow("Invitar a alguien con la app",
                        subtitle: "Le mandas un código. Sus datos quedan en su cuenta.",
                        icon: .link, chevron: true, action: { finish(.invite) })
                    .container(inSheet: true, clipped: true)
                ListRow("Crear cliente sin app",
                        subtitle: "Solo su nombre. Registras tú sus entrenamientos y puedes darle acceso después.",
                        icon: .people, chevron: true, action: { finish(.create) })
                    .container(inSheet: true, clipped: true)
            }
            Spacer().frame(height: 20)
            SecondaryButton("Cancelar", height: 56) { finish(nil) }
        }
    }
}

/// "Crear cliente sin app", straight from the empty Clientes tab.
@MainActor
func addClientWithoutApp(trainer: TrainerController) {
    Task { await createClient(trainer: trainer) }
}

/// Asks the name, creates the client on the server and opens it.
@MainActor
private func createClient(trainer: TrainerController) async {
    guard let name = await askClientName(title: "Cliente sin app",
                                         message: "Escribe su nombre. Podrás cambiarlo después.",
                                         confirmLabel: "Crear") else { return }
    do {
        let client = try await trainer.createClient(name: name)
        Router.shared.homeTab = .clients
        Router.shared.push(.clientDetail(client.ref))
    } catch is NetworkError {
        showMessage("Necesitas internet para crear un cliente. Intenta de nuevo cuando tengas conexión.")
    } catch {
        showMessage(TrainerController.message(error))
    }
}

/// A client's name, typed. Nil if cancelled.
@MainActor
func askClientName(title: String, message: String, initial: String = "", confirmLabel: String) async -> String? {
    await OverlayCenter.shared.dialog { finish in
        AnyView(ClientNameDialog(title: title, message: message, initial: initial, confirmLabel: confirmLabel,
                                 finish: finish))
    }
}

private struct ClientNameDialog: View {
    let title: String
    let message: String
    let initial: String
    let confirmLabel: String
    let finish: (String?) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    private var name: String { String(text.trimmed.prefix(80)) }

    var body: some View {
        AppDialog(title: title) {
            VStack(alignment: .leading, spacing: 12) {
                Text(message)
                    .font(.text(15))
                    .modifier(InkColor(\.ink2))
                    .fixedSize(horizontal: false, vertical: true)
                AppTextField(label: "Nombre", hint: "Nombre del cliente", text: $text, focus: $focused,
                             contentType: .name, capitalization: .words, submitLabel: .done,
                             onSubmit: { if !name.isEmpty { finish(name) } })
            }
        } actions: {
            SecondaryButton("Cancelar", height: 44) { finish(nil) }
            PrimaryButton(confirmLabel, height: 44, action: name.isEmpty || name == initial ? nil : { finish(name) })
        }
        .onAppear {
            text = initial
            focused = true
        }
    }
}

// MARK: - A client without the app

/// "Cambiar nombre", "Darle acceso a la app" and "Eliminar cliente", at the
/// end of the screen of a client without the app.
struct ManagedClientActions: View {
    let client: ClientRef
    @Environment(GymRepository.self) private var repo
    @Environment(RepositoryHub.self) private var repositories
    @Environment(WorkoutCenter.self) private var workouts
    @Environment(TrainerController.self) private var trainer
    @Environment(\.colors) private var c

    private var name: String { trainer.client(client.id)?.name ?? client.name }

    var body: some View {
        ListCard {
            ListRow("Darle acceso a la app", subtitle: "Un código para que vea su historial en su teléfono.",
                    icon: .share, chevron: true, action: { Router.shared.push(.clientAccess(client)) })
            RowDivider(inset: 52)
            ListRow("Cambiar nombre", icon: .edit, action: rename)
            RowDivider(inset: 52)
            ListRow("Eliminar a \(name)", icon: .trash, titleColor: c.red, action: delete)
        }
    }

    private func rename() {
        let client = self.client
        let trainer = self.trainer
        let current = name
        Task {
            guard let new = await askClientName(title: "Cambiar nombre", message: "Así lo verás en Clientes.",
                                                initial: current, confirmLabel: "Guardar") else { return }
            do {
                _ = try await trainer.renameClient(client, to: new)
                showMessage("Ahora se llama \(new).")
            } catch is NetworkError {
                showMessage("Necesitas internet para cambiar el nombre.")
            } catch {
                if !trainer.handleClientLost(error, client) { showMessage(TrainerController.message(error)) }
            }
        }
    }

    private func delete() {
        let client = self.client
        let trainer = self.trainer
        let name = self.name
        let repo = self.repo
        let repositories = self.repositories
        let workouts = self.workouts
        Task {
            // The person may have claimed it meanwhile (then it is theirs:
            // the screen offers Desvincular instead).
            await trainer.refreshClients()
            if let summary = trainer.client(client.id), !summary.managed {
                showMessage("\(summary.name) ya tiene la app; su historial ahora está en su cuenta.")
                return
            }
            let n = repo.sessions.count
            let running = workouts.workout(for: client)
            let ok = await confirm(
                title: "¿Eliminar a \(name)?",
                message: "Se borrará \(name) y todo su historial (\(n) \(plural(n, "sesión", "sesiones"))). "
                    + "No se puede deshacer."
                    + (running == nil ? ""
                        : " Su entrenamiento en curso se termina: podrás guardar sus series en tu historial."),
                confirmLabel: "Eliminar",
                destructive: true
            )
            guard ok else { return }
            // Ended first, so nothing is recorded into an account that is
            // going away. Saved but not committed until the server answers.
            let session = running.flatMap { workouts.finish($0.id) }
            do {
                try await trainer.deleteClient(client)
                Router.shared.popToFirst()
                Router.shared.homeTab = .clients
                if let session, await askKeepClientSessions(
                    title: "Entrenamiento de \(name)",
                    message: "Lo que \(name) hizo hoy se borró con su historial. Puedes guardarlo en el tuyo."
                ) {
                    moveToMyHistory([session], from: client, into: repositories.me)
                    showMessage("Eliminaste a \(name). Su entrenamiento de hoy quedó en tu historial.")
                } else {
                    showMessage("Eliminaste a \(name) y su historial.")
                }
            } catch {
                // Still their client: the workout stays in their history.
                if let session { repo.commitSession(session.id) }
                if error is NetworkError {
                    showMessage("Necesitas internet para eliminar un cliente.")
                } else if !trainer.handleClientLost(error, client) {
                    showMessage(TrainerController.message(error))
                }
            }
        }
    }
}

/// The code for a client without the app to claim their history.
struct ClientAccessScreen: View {
    @Environment(GymRepository.self) private var repo
    @Environment(TrainerController.self) private var trainer
    @State private var created: NewInvitation?
    @State private var creating = false

    private var client: ClientRef { repo.client ?? ClientRef(id: "", name: "") }
    private var name: String { trainer.client(client.id)?.name ?? client.name }

    private func create() {
        let client = self.client
        Task {
            creating = true
            defer { creating = false }
            do {
                created = try await trainer.createClaimCode(for: client)
            } catch is NetworkError {
                showMessage("Necesitas internet para crear el código.")
            } catch {
                if !trainer.handleClientLost(error, client) { showMessage(TrainerController.message(error)) }
            }
        }
    }

    private func message(_ code: NewInvitation) -> String {
        "Registré tus entrenamientos en Rep Counter. Descarga la app y abre este enlace en tu iPhone para "
            + "ver todo tu historial: \(code.url)\nO, al crear tu cuenta, toca \"Tengo un código de mi entrenador\" "
            + "y escribe \(code.groupedCode)."
    }

    var body: some View {
        VStack(spacing: 0) {
            BackHeader()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ScreenTitle("Darle acceso a la app",
                                subtitle: "Que \(name) descargue RepCounter y cree su cuenta con este código; "
                                    + "verá todo su historial. Si ya tiene cuenta, puede agregarlo desde ahí.")
                    if let created {
                        InvitationCard(invitation: created, message: message(created), shareLabel: "Compartir código")
                        Text("Cada código sirve una sola vez. Al crear otro, el anterior deja de servir.")
                            .font(.text(13))
                            .modifier(InkColor(\.ink2))
                            .fixedSize(horizontal: false, vertical: true)
                        SecondaryButton("Crear otro código", height: 44, fontSize: 15,
                                        action: creating ? nil : create)
                    } else {
                        PrimaryButton("Crear código", busy: creating, action: create)
                    }
                }
                .padding(EdgeInsets(top: 8, leading: kGutter, bottom: 24, trailing: kGutter))
            }
        }
    }
}

// MARK: - A client who claimed their data

/// Clients moving right now.
@MainActor private var movingClients: Set<String> = []

/// Moves every client who claimed their data and that nothing is being
/// recorded for anymore: their pending changes go to the new id, their
/// screens give way to the new client's, and the list is refreshed. Called
/// whenever a client moves and whenever the screens change.
@MainActor
func settleMovedClients(trainer: TrainerController, repositories: RepositoryHub, workouts: WorkoutCenter) {
    for move in trainer.movedClients
    where !movingClients.contains(move.old.id) && !recordingFor(move.old, workouts: workouts) {
        movingClients.insert(move.old.id)
        let router = Router.shared
        if let first = router.path.firstIndex(where: { $0.client == move.old }) {
            for route in router.path[first...] { router.blocked.remove(route) }
            router.path = Array(router.path.prefix(first)) + [.clientDetail(move.new)]
        }
        repositories.moveClient(move.old, to: move.new)
        trainer.clientMoveSettled(move.old)
        movingClients.remove(move.old.id)
        showMessage("\(move.new.name) ya tiene la app; su historial ahora está en su cuenta.")
        Task { await trainer.refreshClients() }
    }
}
