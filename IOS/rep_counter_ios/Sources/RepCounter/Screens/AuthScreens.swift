import SwiftUI

/// Screen that fills the viewport but scrolls when the keyboard needs room,
/// keeping its last child pinned to the bottom.
struct FullHeightScroll<Content: View>: View {
    var padding = EdgeInsets(top: 0, leading: kGutter, bottom: 16, trailing: kGutter)
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) { content }
                    .padding(padding)
                    .frame(minHeight: geo.size.height, alignment: .top)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }
}

struct OrDivider: View {
    @Environment(\.colors) private var c

    var body: some View {
        Text("o")
            .font(.text(15))
            .foregroundStyle(c.ink3)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
    }
}

/// "¿No tienes cuenta? Crear cuenta".
struct AuthSwitchLine: View {
    let question: String
    let action: String
    let onTap: () -> Void
    @Environment(\.colors) private var c

    var body: some View {
        HStack(spacing: 6) {
            Text(question).font(.text(15)).foregroundStyle(c.ink2)
            TextAction(label: action, colorKey: \.ink, weight: .semibold, size: 15, action: onTap)
        }
        .frame(maxWidth: .infinity)
    }
}

@MainActor
func goToConnectionAfterAuth() {
    Router.shared.reset(to: .connection)
}

struct LoginScreen: View {
    @Environment(AuthController.self) private var auth
    @State private var email = ""
    @State private var password = ""
    @State private var busy = false
    @FocusState private var emailFocused: Bool
    @FocusState private var passwordFocused: Bool

    private func run(_ action: @escaping () async throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await action()
                goToConnectionAfterAuth()
            } catch let error as AuthError {
                showMessage(error.message)
            } catch {}
        }
    }

    private func signIn() {
        run { try await auth.signIn(email, password) }
    }

    var body: some View {
        FullHeightScroll {
            Spacer().frame(height: 40)
            AppLogo()
            Spacer().frame(height: 24)
            ScreenTitle("Inicia sesión", subtitle: "Tus rutinas y tu historial se guardan en tu cuenta.")
            Spacer().frame(height: 24)
            AppTextField(label: "Correo", hint: "nombre@correo.com", text: $email, focus: $emailFocused,
                         keyboard: .emailAddress, contentType: .emailAddress, capitalization: .never,
                         submitLabel: .next, onSubmit: { passwordFocused = true })
            Spacer().frame(height: 16)
            AppTextField(label: "Contraseña", hint: "Tu contraseña", text: $password, focus: $passwordFocused,
                         secure: true, contentType: .password, capitalization: .never,
                         submitLabel: .done, onSubmit: signIn) {
                TextAction(label: "¿La olvidaste?", weight: .semibold, size: 13) {
                    showMessage("Recuperar la contraseña todavía no está disponible: "
                        + "falta configurar el envío de correos.")
                }
                .frame(height: 16)
            }
            Spacer().frame(height: 32)
            PrimaryButton("Entrar", height: 56, fontSize: 17, busy: busy, action: signIn)
            OrDivider()
            SecondaryButton("Continuar con Google", height: 56, fontSize: 17, action: busy ? nil : {
                run { try await auth.signInWithGoogle() }
            })
            Spacer().frame(height: 16)
            TrainerCodeEntry()
            Spacer(minLength: 24)
            AuthSwitchLine(question: "¿No tienes cuenta?", action: "Crear cuenta") {
                Router.shared.push(.register)
            }
        }
        .onAppear {
            if auth.sessionExpired {
                showMessage("Tu sesión terminó. Vuelve a iniciar sesión.")
            }
        }
    }
}

struct RegisterScreen: View {
    @Environment(\.colors) private var c
    @Environment(AuthController.self) private var auth
    @Environment(TrainerController.self) private var trainer
    @State private var name = ""
    @State private var email = ""
    @State private var password = ""
    @State private var busy = false
    @FocusState private var nameFocused: Bool
    @FocusState private var emailFocused: Bool
    @FocusState private var passwordFocused: Bool

    private func run(_ action: @escaping () async throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await action()
                goToConnectionAfterAuth()
            } catch let error as AuthError {
                showMessage(error.message)
            } catch {}
        }
    }

    private func submit() {
        // With a claim pending, the new account takes over the history the
        // trainer recorded; it is not offered again once signed in.
        guard let claim = trainer.pendingClaim else {
            return run { try await auth.signUp(name, email, password) }
        }
        let who = trainer.claimPreview?.trainerName ?? "tu entrenador"
        trainer.offeringClaim = true
        busy = true
        Task {
            defer {
                busy = false
                trainer.offeringClaim = false
            }
            do {
                try await auth.signUp(name, email, password, claimCode: claim)
                trainer.clearPendingClaim()
                showMessage("Listo: ya ves el historial que registró \(who).")
                goToConnectionAfterAuth()
            } catch let error as AuthError {
                // A code that can never work is dropped: the account can be
                // created without it. An email in use keeps it for Entrar.
                if let code = error.code, code.hasPrefix("claim_") { trainer.clearPendingClaim() }
                showMessage(error.message)
            } catch {}
        }
    }

    var body: some View {
        FullHeightScroll {
            RoundButton(.back, label: "Volver a iniciar sesión", background: c.raised) { Router.shared.pop() }
            Spacer().frame(height: 16)
            ScreenTitle("Crea tu cuenta")
            Spacer().frame(height: 16)
            TrainerCodeEntry(registering: true)
            Spacer().frame(height: 24)
            AppTextField(label: "Nombre", hint: "Cómo te llamas", text: $name, focus: $nameFocused,
                         contentType: .name, capitalization: .words, submitLabel: .next,
                         onSubmit: { emailFocused = true })
            Spacer().frame(height: 16)
            AppTextField(label: "Correo", hint: "nombre@correo.com", text: $email, focus: $emailFocused,
                         keyboard: .emailAddress, contentType: .emailAddress, capitalization: .never,
                         submitLabel: .next, onSubmit: { passwordFocused = true })
            Spacer().frame(height: 16)
            AppTextField(label: "Contraseña", hint: "Mínimo 8 caracteres", text: $password,
                         focus: $passwordFocused, secure: true, contentType: .newPassword,
                         capitalization: .never, submitLabel: .done, onSubmit: submit)
            Spacer().frame(height: 32)
            PrimaryButton("Crear cuenta", height: 56, fontSize: 17, busy: busy, action: submit)
            OrDivider()
            SecondaryButton("Continuar con Google", height: 56, fontSize: 17, action: busy ? nil : {
                run { try await auth.signInWithGoogle() }
            })
            Spacer(minLength: 24)
            AuthSwitchLine(question: "¿Ya tienes cuenta?", action: "Inicia sesión") {
                Router.shared.pop()
            }
        }
    }
}
