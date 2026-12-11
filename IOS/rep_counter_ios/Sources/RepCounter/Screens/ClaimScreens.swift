// Claiming the history a trainer recorded for someone without the app.
//
// The trainer shares a code (repcounter://claim/{code}). Signed out, the
// person sees who recorded what and creates an account with the code: the
// account takes over that history. Signed in, the history is added to the
// account they already have. Claim codes and invitation codes look alike,
// so a typed code is tried as a claim first and then as an invitation.

import SwiftUI

// MARK: - Using a code

/// A code typed in "Tengo un código": a claim if the server knows it as
/// one, else an invitation (which needs an account, so signed out it waits
/// for sign in).
@MainActor
func useTrainerCode(_ code: String, trainer: TrainerController, signedIn: Bool) async {
    let preview: ClaimPreview
    do {
        preview = try await trainer.previewClaim(code)
    } catch let error as ApiError where error.status == 404 {
        if signedIn {
            await acceptInvitation(code: code, trainer: trainer)
        } else {
            trainer.receiveInviteCode(code)
            showMessage("Guardamos el código. Cuando entres a tu cuenta podrás aceptar la invitación de tu entrenador.")
        }
        return
    } catch {
        showMessage(TrainerController.message(error))
        return
    }
    trainer.offeringCode = true
    defer { trainer.offeringCode = false }
    if signedIn {
        await mergeClaim(code: code, preview: preview, trainer: trainer)
    } else {
        trainer.receiveClaimCode(code, preview: preview)
        trainer.claimIntroShown = true
        await introduceClaim(code: code, preview: preview, trainer: trainer)
    }
}

/// The codes waiting (a claim, from a link or typed signed out; an
/// invitation, from a link), offered one after the other: a dialog never
/// replaces another, which would count as declining it.
///
/// The claim goes first: signed out, explained once on the login screen;
/// signed in, offered to add to the account. Then the invitation, signed in.
@MainActor
func offerPendingCodes(trainer: TrainerController, auth: AuthController) {
    guard !trainer.offeringCode else { return }
    let signedIn = auth.signedIn
    let claimReady = trainer.pendingClaim != nil
        && (signedIn || (!trainer.claimIntroShown && Router.shared.root == .login))
    let inviteReady = signedIn && trainer.pendingCode != nil
    guard claimReady || inviteReady else { return }
    trainer.offeringCode = true
    Task {
        defer { trainer.offeringCode = false }
        if claimReady, let code = trainer.pendingClaim {
            if !signedIn { trainer.claimIntroShown = true }
            await offerClaim(code: code, signedIn: signedIn, trainer: trainer)
        }
        // The code stays saved until it is accepted, declined or found to
        // be useless; a network failure keeps it for later.
        if auth.signedIn, let code = trainer.pendingCode {
            await acceptInvitation(code: code, trainer: trainer)
        }
    }
}

@MainActor
private func offerClaim(code: String, signedIn: Bool, trainer: TrainerController) async {
    let preview: ClaimPreview
    do {
        preview = try await trainer.previewClaim(code)
    } catch {
        claimFailed(error, code: code, trainer: trainer)
        return
    }
    if signedIn {
        await mergeClaim(code: code, preview: preview, trainer: trainer)
    } else {
        await introduceClaim(code: code, preview: preview, trainer: trainer)
    }
}

/// Like `confirm`, but nil when the dialog was closed without choosing
/// (another one took its place): a code offered that way is kept.
@MainActor
func ask(title: String, message: String, confirmLabel: String, cancelLabel: String) async -> Bool? {
    await OverlayCenter.shared.dialog { finish in
        AnyView(AppDialog(title: title, stacked: true) {
            Text(message)
                .font(.text(15))
                .modifier(InkColor(\.ink2))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        } actions: {
            PrimaryButton(confirmLabel, height: 44) { finish(true) }
            SecondaryButton(cancelLabel, height: 44) { finish(false) }
        })
    }
}

/// The code can never work (not found, expired, used, own): forget it.
/// Offline or a server hiccup: keep it for later.
@MainActor
private func claimFailed(_ error: Error, code: String, trainer: TrainerController) {
    showMessage(TrainerController.message(error))
    if let error = error as? ApiError, error.isPermanent, trainer.pendingClaim == code {
        trainer.clearPendingClaim()
    }
}

/// "{n} sesiones", or "tu entrenamiento" when there are none yet.
private func sessionsText(_ n: Int) -> String {
    "\(n) \(plural(n, "sesión", "sesiones"))"
}

private enum ClaimIntroChoice {
    case register, login, decline
}

/// Signed out: who recorded what, and the way to see it.
@MainActor
private func introduceClaim(code: String, preview: ClaimPreview, trainer: TrainerController) async {
    let choice: ClaimIntroChoice? = await OverlayCenter.shared.dialog { finish in
        AnyView(AppDialog(title: "Tu historial te espera", stacked: true) {
            Text("\(preview.trainerName) registró tu entrenamiento (\(sessionsText(preview.sessions))). "
                + "Crea tu cuenta para verlo.")
                .font(.text(15))
                .modifier(InkColor(\.ink2))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        } actions: {
            PrimaryButton("Crear cuenta", height: 44) { finish(.register) }
            SecondaryButton("Ya tengo cuenta", height: 44) { finish(.login) }
            SecondaryButton("Ahora no", height: 44) { finish(.decline) }
        })
    }
    switch choice {
    case .register:
        if Router.shared.top != .register { Router.shared.push(.register) }
    case .login:
        if Router.shared.top == .register { Router.shared.pop() }
        showMessage("Inicia sesión: después podrás agregar ese historial a tu cuenta.")
    case .decline:
        if trainer.pendingClaim == code { trainer.clearPendingClaim() }
    case nil:
        // Closed without choosing: the code stays for Crear cuenta.
        break
    }
}

/// Signed in: adds the claimed history to the account.
@MainActor
private func mergeClaim(code: String, preview: ClaimPreview, trainer: TrainerController) async {
    func done() {
        if trainer.pendingClaim == code { trainer.clearPendingClaim() }
    }
    let n = preview.sessions
    guard let ok = await ask(
        title: "\(preview.trainerName) registró tu entrenamiento",
        message: "Se agregará a tu cuenta: \(sessionsText(n)) y sus rutinas.\n\n\(preview.trainerName) quedará "
            + "vinculado a tu cuenta y podrá ver todo tu historial, no solo estas sesiones. "
            + "Puedes desvincularte cuando quieras en Ajustes.",
        confirmLabel: "Agregar a mi cuenta",
        cancelLabel: "Ahora no"
    ) else { return }
    guard ok else { return done() }
    do {
        try await trainer.acceptClaim(code)
        done()
        showMessage("Listo: el historial que registró \(preview.trainerName) ya está en tu cuenta.")
        // What moved in may be older than this phone's last sync.
        await trainer.repositories.me.refetchAll()
    } catch {
        claimFailed(error, code: code, trainer: trainer)
    }
}

// MARK: - Login and Crear cuenta

/// "Tengo un código de mi entrenador" on the login and sign up screens,
/// and, with a claim pending, what it brings.
struct TrainerCodeEntry: View {
    /// On Crear cuenta: the account will take over the claimed history.
    var registering = false
    @Environment(TrainerController.self) private var trainer
    @Environment(\.colors) private var c

    var body: some View {
        if trainer.pendingClaim != nil {
            let who = trainer.claimPreview?.trainerName ?? "Tu entrenador"
            let n = trainer.claimPreview?.sessions
            let what = n.map { " (\(sessionsText($0)))" } ?? ""
            VStack(alignment: .leading, spacing: 8) {
                NoteBox(registering
                    ? "\(who) registró tu entrenamiento\(what). Al crear tu cuenta lo verás en tu historial."
                    : "\(who) registró tu entrenamiento\(what). Al entrar podrás agregarlo a tu cuenta.",
                    icon: .people)
                TextAction(label: "No usar el código", colorKey: \.ink2, weight: .semibold, size: 13) {
                    trainer.clearPendingClaim()
                }
                .padding(.leading, 4)
            }
        } else {
            TextAction(label: "Tengo un código de mi entrenador", colorKey: \.ink, weight: .semibold, size: 15) {
                Task {
                    guard let code = await askInvitationCode() else { return }
                    await useTrainerCode(code, trainer: trainer, signedIn: false)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}
