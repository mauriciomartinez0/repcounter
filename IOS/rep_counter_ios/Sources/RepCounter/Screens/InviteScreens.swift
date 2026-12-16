// Invitations between a trainer and a client.
//
// The trainer creates a code (shown only then: the server keeps just a hash)
// and shares it as text, link or QR. The client types it in Ajustes or opens
// the link repcounter://invite/{code}, sees who sent it and accepts.
// Ajustes also holds the trainer mode switch and the user's trainers.

import CoreImage.CIFilterBuiltins
import SwiftUI

// MARK: - Trainer: invitations

struct InvitationsScreen: View {
    @Environment(TrainerController.self) private var trainer
    @Environment(\.colors) private var c
    @State private var created: NewInvitation?
    @State private var creating = false
    @State private var pending: [PendingInvitation]?
    @State private var problem: String?

    private func create() {
        Task {
            creating = true
            defer { creating = false }
            do {
                created = try await trainer.createInvitation()
                await loadPending()
            } catch {
                showMessage(TrainerController.message(error))
            }
        }
    }

    private func loadPending() async {
        do {
            pending = try await trainer.pendingInvitations()
            problem = nil
        } catch {
            problem = TrainerController.message(error)
        }
    }

    private func revoke(_ invitation: PendingInvitation) {
        Task {
            let ok = await confirm(
                title: "¿Anular la invitación?",
                message: "Su código deja de servir. Puedes crear otra cuando quieras.",
                confirmLabel: "Anular",
                destructive: true
            )
            guard ok else { return }
            do {
                try await trainer.revokeInvitation(invitation.id)
                pending?.removeAll { $0.id == invitation.id }
                if created?.id == invitation.id { created = nil }
                showMessage("Invitación anulada.")
            } catch {
                showMessage(TrainerController.message(error))
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            BackHeader()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ScreenTitle("Invitar cliente",
                                subtitle: "Tu cliente abre el enlace o escribe el código en Ajustes › Entrenador. "
                                    + "Cada código sirve una sola vez.")
                    if let created {
                        InvitationCard(invitation: created)
                        SecondaryButton("Crear otra invitación", height: 44, fontSize: 15,
                                        action: creating ? nil : create)
                    } else {
                        PrimaryButton("Crear invitación", busy: creating, action: create)
                    }
                    pendingSection
                }
                .padding(EdgeInsets(top: 8, leading: kGutter, bottom: 24, trailing: kGutter))
            }
            .refreshable { await loadPending() }
        }
        .task { await loadPending() }
    }

    @ViewBuilder
    private var pendingSection: some View {
        if let pending, !pending.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle("Sin usar")
                ListCard {
                    ForEach(Array(pending.enumerated()), id: \.element.id) { i, invitation in
                        if i > 0 { RowDivider() }
                        row(invitation)
                    }
                }
                Text("Por seguridad, el código solo se ve al crearlo. Si lo perdiste, anula esa invitación "
                    + "y crea otra.")
                    .font(.text(13))
                    .foregroundStyle(c.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, c.container == .plain ? 0 : 16)
            }
        } else if let problem {
            NoteBox(problem, kind: .warning, icon: .warning)
        }
    }

    private func row(_ invitation: PendingInvitation) -> some View {
        let title = invitation.id == created?.id
            ? "La que acabas de crear"
            : invitation.createdAt.map { "Creada el \(formatShortDate($0))" } ?? "Invitación"
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.text(17)).foregroundStyle(c.ink)
                if let expires = invitation.expiresAt {
                    Text("Vence el \(formatDayLower(expires)) a las \(formatTime(expires))")
                        .font(.text(13))
                        .foregroundStyle(c.ink2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            TextAction(label: "Anular", color: c.red, weight: .semibold, size: 15) { revoke(invitation) }
                .fixedSize()
                .accessibilityLabel("Anular la invitación: \(title)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(minHeight: 68)
    }
}

/// The code, big, with its QR and the ways to send it. Also the code a
/// client without the app gets to claim their data (`message`, `shareLabel`).
struct InvitationCard: View {
    let invitation: NewInvitation
    /// What is shared before the expiry; nil for an invitation's.
    var message: String? = nil
    var shareLabel = "Compartir invitación"
    @Environment(\.colors) private var c

    private var expiry: String? {
        invitation.expiresAt.map { "Vence el \(formatDayLower($0)) a las \(formatTime($0))." }
    }

    private var shareText: String {
        (message ?? "Quiero ser tu entrenador en Rep Counter. Abre este enlace en tu iPhone: \(invitation.url)\n"
            + "O escribe el código \(invitation.groupedCode) en Ajustes › Entrenador.")
            + (expiry.map { " \($0)" } ?? "")
    }

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 4) {
                AppLabel("Código")
                Text(invitation.groupedCode)
                    .font(.text(40, .bold))
                    .tracking(2)
                    .monospacedDigit()
                    .foregroundStyle(c.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .textSelection(.enabled)
                    .accessibilityLabel("Código \(invitation.code.map(String.init).joined(separator: " "))")
            }
            if let qr = QRCode.image(invitation.url) {
                Image(uiImage: qr)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 168, height: 168)
                    .padding(12)
                    // Black on white in every theme, so any camera reads it.
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel("Código QR")
            }
            if let expiry {
                Text(expiry).font(.text(13)).foregroundStyle(c.ink2)
            }
            ShareLink(item: shareText) {
                HStack(spacing: 8) {
                    AppIcon(.share, size: 20, color: c.btnInk)
                    Text(shareLabel).font(.text(17, .semibold)).foregroundStyle(c.btnInk)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 56)
                .background(c.btnBg, in: RoundedRectangle(cornerRadius: kRadius))
            }
            .buttonStyle(PressableStyle())
            SecondaryButton("Copiar código", height: 44, fontSize: 15) {
                UIPasteboard.general.string = invitation.groupedCode
                showMessage("Código copiado.")
            }
        }
        .frame(maxWidth: .infinity)
        .card()
    }
}

enum QRCode {
    /// `text` as a QR code, one pixel per module scaled up without blur.
    static func image(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

// MARK: - Client: accepting

/// Shows who sent `code` and, if the user agrees, accepts it.
@MainActor
func acceptInvitation(code: String, trainer: TrainerController) async {
    /// A code from a link stays saved until there is an answer for it.
    func done() {
        if trainer.pendingCode == code { trainer.clearPendingCode() }
    }
    /// The code can never work (not found, expired, used, own): forget it.
    /// Offline or a server hiccup: keep it for later.
    func failed(_ error: Error) {
        showMessage(TrainerController.message(error))
        if let error = error as? ApiError, error.isPermanent { done() }
    }
    let who: TrainerLink
    do {
        who = try await trainer.previewInvitation(code)
    } catch {
        failed(error)
        return
    }
    // Closed without choosing: kept for later. "Ahora no": forgotten.
    guard let ok = await ask(
        title: "\(who.name) quiere ser tu entrenador",
        message: "Podrá ver tu historial y tu progreso, registrar entrenamientos por ti y asignarte rutinas. "
            + "Puedes desvincularlo cuando quieras en Ajustes.",
        confirmLabel: "Aceptar",
        cancelLabel: "Ahora no"
    ) else { return }
    guard ok else { return done() }
    do {
        _ = try await trainer.acceptInvitation(code)
        done()
        showMessage("Listo: \(who.name) es tu entrenador.")
        await trainer.repositories.me.sync()
    } catch {
        failed(error)
    }
}

/// The code a trainer gave, typed. Nil if cancelled.
@MainActor
func askInvitationCode() async -> String? {
    await OverlayCenter.shared.dialog { finish in
        AnyView(CodeDialog(finish: finish))
    }
}

private struct CodeDialog: View {
    let finish: (String?) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    private var code: String { TrainerController.normalized(text) }

    var body: some View {
        AppDialog(title: "Código de tu entrenador") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Son 8 letras y números, como ABCD-EFGH.")
                    .font(.text(15))
                    .modifier(InkColor(\.ink2))
                    .fixedSize(horizontal: false, vertical: true)
                AppTextField(label: "Código", hint: "ABCD-EFGH", text: $text, focus: $focused,
                             capitalization: .characters, submitLabel: .go,
                             onSubmit: { if code.count >= 8 { finish(code) } })
                    .autocorrectionDisabled()
            }
        } actions: {
            SecondaryButton("Cancelar", height: 44) { finish(nil) }
            PrimaryButton("Seguir", height: 44, action: code.count < 8 ? nil : { finish(code) })
        }
        .onAppear { focused = true }
    }
}

// MARK: - Ajustes

/// "Modo entrenador": invite clients and work on their data.
struct TrainerModeSection: View {
    @Environment(AuthController.self) private var auth
    @Environment(TrainerController.self) private var trainer
    @Environment(RepositoryHub.self) private var repositories
    @Environment(WorkoutCenter.self) private var workouts
    @Environment(\.colors) private var c
    @State private var busy = false

    private var isTrainer: Bool { auth.user?.isTrainer ?? false }

    private func toggle(_ on: Bool) {
        Task {
            busy = true
            defer { busy = false }
            // Sessions recorded for clients that never reached their
            // accounts, to keep in the user's history if wanted.
            var keep: [(ClientRef, [WorkoutSession])] = []
            if !on {
                // Clients' workouts in progress: they end once this is
                // confirmed, saved as they are.
                let running = workouts.workouts.filter { $0.client != nil }
                // What can still go up does, before the links end.
                await repositories.syncAll()
                // Clients without the app are not unlinked: their copies
                // (and changes waiting) stay until trainer mode is back.
                let clientRepos = repositories.clientRepositories.filter { repo in
                    repo.client.map { !trainer.isManaged($0) } ?? false
                }
                let pending = clientRepos.reduce(0) { $0 + $1.pendingChanges }
                @MainActor func unsentSessions() -> [(ClientRef, [WorkoutSession])] {
                    clientRepos.compactMap { repo in repo.client.map { ($0, repo.unsyncedSessions()) } }
                        .filter { !$0.1.isEmpty }
                }
                var unsent = unsentSessions()
                let n = trainer.clients?.filter { !$0.managed }.count ?? 0
                let managed = trainer.clients?.filter(\.managed).count ?? 0
                let who = n == 0 ? "tus clientes" : n == 1 ? "tu cliente" : "tus \(n) clientes"
                let lost = pending > 0
                    ? " Hay \(pending) \(plural(pending, "cambio", "cambios")) de tus clientes que todavía no "
                        + "\(plural(pending, "llegó", "llegaron")) al servidor, probablemente por falta de internet: "
                        + "no se \(plural(pending, "subirá", "subirán")) a sus cuentas."
                    : " Sus datos se quedan en sus cuentas."
                let kept = managed == 0 ? ""
                    : managed == 1
                    ? " Tu cliente sin app se conserva y vuelve a aparecer al activar el modo entrenador de nuevo."
                    : " Tus \(managed) clientes sin app se conservan y vuelven a aparecer al activar el modo "
                        + "entrenador de nuevo."
                let ok = await confirm(
                    title: "¿Desactivar el modo entrenador?",
                    message: (n == 0 && managed > 0
                        ? "Se anulan las invitaciones sin usar."
                        : "Termina el vínculo con \(who)\(managed > 0 ? " con la app" : "") y se anulan las "
                            + "invitaciones sin usar.")
                        + lost + kept
                        + (running.isEmpty ? ""
                            : " Se \(plural(running.count, "termina", "terminan")) \(describeWorkouts(running)), "
                                + "con las series que ya se hicieron."),
                    confirmLabel: "Desactivar",
                    destructive: true
                )
                guard ok else { return }
                if !running.isEmpty {
                    // Before the links end: their sessions go up now if they
                    // can, and are offered below like the others if not.
                    workouts.endAll { $0.client != nil }
                    await repositories.syncAll()
                    unsent = unsentSessions()
                }
                let count = unsent.reduce(0) { $0 + $1.1.count }
                if count > 0, await askKeepClientSessions(
                    title: "Entrenamientos sin subir",
                    message: "\(count) \(plural(count, "entrenamiento", "entrenamientos")) que registraste para "
                        + "tus clientes no \(plural(count, "llegó", "llegaron")) a sus cuentas. "
                        + "Puedes guardarlos en tu historial."
                ) {
                    keep = unsent
                }
            }
            do {
                try await trainer.setTrainerMode(on, auth: auth)
                for (client, sessions) in keep {
                    moveToMyHistory(sessions, from: client, into: repositories.me)
                }
                showMessage(on
                    ? "Modo entrenador activado. Tus clientes están en la pestaña Clientes."
                    : "Modo entrenador desactivado.")
            } catch {
                showMessage(TrainerController.message(error))
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Modo entrenador")
            ListCard {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Modo entrenador").font(.text(17)).foregroundStyle(c.ink)
                        Text("Invita a tus clientes, registra sus entrenamientos y asígnales rutinas.")
                            .font(.text(13))
                            .foregroundStyle(c.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if busy {
                        ProgressView().tint(c.ink).frame(width: 51, height: 44)
                    } else {
                        AppSwitch(value: isTrainer, label: "Modo entrenador") { toggle($0) }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
    }
}

/// "Entrenador": the user's trainers, and a way to accept a code.
struct MyTrainersSection: View {
    @Environment(TrainerController.self) private var trainer
    @Environment(\.colors) private var c

    private func enterCode() {
        Task {
            guard let code = await askInvitationCode() else { return }
            // A claim code (history a trainer recorded) or an invitation.
            await useTrainerCode(code, trainer: trainer, signedIn: true)
        }
    }

    private func unlink(_ link: TrainerLink) {
        Task {
            let ok = await confirm(
                title: "¿Desvincular a \(link.name)?",
                message: "Dejará de ver tus datos y de registrar entrenamientos por ti. Lo que registró y las "
                    + "rutinas que te asignó se quedan en tu cuenta, y podrás cambiarlas.",
                confirmLabel: "Desvincular",
                destructive: true
            )
            guard ok else { return }
            do {
                try await trainer.unlinkTrainer(link)
                showMessage("Desvinculaste a \(link.name).")
            } catch {
                showMessage(TrainerController.message(error))
            }
        }
    }

    var body: some View {
        let trainers = trainer.trainers ?? []
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Entrenador")
            ListCard {
                ForEach(trainers) { link in
                    HStack(spacing: 12) {
                        AppIcon(.people, color: c.ink)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(link.name).font(.text(17)).foregroundStyle(c.ink)
                            Text(link.linkedAt.map { "Tu entrenador desde el \(formatShortDate($0))" }
                                ?? "Tu entrenador")
                                .font(.text(13))
                                .foregroundStyle(c.ink2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        TextAction(label: "Desvincular", color: c.red, weight: .semibold, size: 15) { unlink(link) }
                            .fixedSize()
                            .accessibilityLabel("Desvincular a \(link.name)")
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .frame(minHeight: 68)
                    RowDivider(inset: 52)
                }
                ListRow("Tengo un código",
                        subtitle: trainers.isEmpty ? "De tu entrenador, para que vea tu progreso y te asigne rutinas."
                            : nil,
                        icon: .link, chevron: true, action: enterCode)
            }
        }
        .task { await trainer.refreshTrainers() }
    }
}
