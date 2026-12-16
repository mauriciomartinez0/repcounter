import SwiftUI

struct SettingsScreen: View {
    @Environment(RepositoryHub.self) private var repositories
    @Environment(AuthController.self) private var auth
    @Environment(SettingsController.self) private var settings
    @Environment(SensorService.self) private var sensor
    @Environment(TrainerController.self) private var trainer
    @Environment(WorkoutCenter.self) private var workouts
    @Environment(\.colors) private var c

    /// Tries to upload pending changes first (the clients' too, for a
    /// trainer); if some cannot go up, asks before deleting them along with
    /// this phone's copy of the account. The same question says that the
    /// workouts in progress end: only once it is answered are they ended,
    /// saved and uploaded. Whatever of them cannot go up is asked about again.
    private func signOut() async {
        if repositories.pendingChanges > 0 { await repositories.syncAll() }
        let pending = repositories.pendingChanges
        let running = workouts.workouts
        if pending > 0 || !running.isEmpty {
            let n = running.count
            let ending = running.isEmpty ? ""
                : "Se \(plural(n, "termina", "terminan")) \(describeWorkouts(running)), con las series que ya "
                    + "se hicieron."
            let lost = pending == 0 ? ""
                : "Hay \(pending) \(plural(pending, "cambio", "cambios")) que todavía no "
                    + "\(plural(pending, "llegó", "llegaron")) al servidor, probablemente por falta de internet. "
                    + "Si cierras sesión ahora, \(plural(pending, "se pierde", "se pierden"))."
            let ok = await confirm(
                title: pending > 0 ? "¿Cerrar sesión sin subir todo?" : "¿Cerrar sesión?",
                message: [ending, lost].filter { !$0.isEmpty }.joined(separator: " "),
                confirmLabel: "Cerrar sesión",
                destructive: true
            )
            if !ok { return }
        }
        if !running.isEmpty {
            workouts.endAll()
            await repositories.syncAll()
            let unsent = repositories.pendingChanges - pending
            if unsent > 0 {
                // Kept on this phone if the user stays: nothing is lost then.
                let ok = await confirm(
                    title: "¿Cerrar sesión sin subir todo?",
                    message: "\(unsent) \(plural(unsent, "cambio", "cambios")) de los entrenamientos que "
                        + "terminaste no \(plural(unsent, "llegó", "llegaron")) al servidor. "
                        + "Si cierras sesión ahora, \(plural(unsent, "se pierde", "se pierden")).",
                    confirmLabel: "Cerrar sesión",
                    destructive: true
                )
                if !ok { return }
            }
        }
        sensor.cancel()
        // Codes from links were for this person, not whoever signs in next.
        trainer.clearPendingCode()
        trainer.clearPendingClaim()
        repositories.discardUserData()
        // The app returns to the login screen on its own when the session ends.
        await auth.signOut()
    }

    private func accountRow(_ label: String, _ value: String, size: CGFloat = 17) -> some View {
        HStack(spacing: 16) {
            Text(label).font(.text(17)).foregroundStyle(c.ink)
            Text(value)
                .font(.text(size))
                .foregroundStyle(c.ink2)
                .lineLimit(1)
                .truncationMode(.middle)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .accessibilityElement(children: .combine)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title)
            content()
        }
    }

    private var developerRow: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Modo desarrollador").font(.text(17)).foregroundStyle(c.ink)
                Text("Graba cada serie con los datos del sensor para revisar el conteo.")
                    .font(.text(13))
                    .foregroundStyle(c.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            AppSwitch(value: settings.developerMode, label: "Modo desarrollador") {
                settings.setDeveloperMode($0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    var body: some View {
        VStack(spacing: 0) {
            BackHeader()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ScreenTitle("Ajustes")
                    section("Apariencia") {
                        ListCard {
                            ListRow("Modo oscuro", icon: .moon) {
                                AppSwitch(value: settings.darkMode, label: "Modo oscuro") { settings.setDarkMode($0) }
                            }
                            RowDivider()
                            ThemePicker(selected: settings.theme, dark: settings.darkMode) { settings.setTheme($0) }
                        }
                    }
                    section("Cuenta") {
                        ListCard {
                            accountRow("Nombre", auth.user?.name ?? "—")
                            RowDivider()
                            accountRow("Correo", auth.user?.email ?? "—", size: 15)
                        }
                    }
                    MyTrainersSection()
                    TrainerModeSection()
                    section("Sincronización") { SyncStatusCard() }
                    section("Sensor") {
                        // Which one, and "Cambiar de sensor", live in the connection screen.
                        ListCard {
                            ListRow(sensor.connectedSensor?.displayName ?? "Sin conectar",
                                    subtitle: sensor.connected ? "Conectado" : nil,
                                    icon: .sensor, chevron: true,
                                    action: { Router.shared.push(.connection(then: nil)) })
                        }
                    }
                    section("Desarrollador") {
                        ListCard {
                            developerRow
                            if settings.developerMode {
                                RowDivider()
                                ListRow("Panel desarrollador", icon: .code, chevron: true,
                                        action: { Router.shared.push(.devPanel) })
                            }
                        }
                    }
                }
                .padding(EdgeInsets(top: 8, leading: kGutter, bottom: 24, trailing: kGutter))
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                signOutButton
                    .padding(EdgeInsets(top: 12, leading: kGutter, bottom: 12, trailing: kGutter))
                    .background(c.bg.ignoresSafeArea())
            }
        }
    }

    private var signOutButton: some View {
        Pressable(action: { Task { await signOut() } }) {
            Text("Cerrar sesión")
                .font(.text(17, .semibold))
                .foregroundStyle(c.red)
                .frame(maxWidth: .infinity)
                .frame(height: 56)
                .background(c.fill, in: RoundedRectangle(cornerRadius: kRadius))
        }
    }
}

private struct SyncStatusCard: View {
    @Environment(GymRepository.self) private var repo
    @Environment(\.colors) private var c

    private var lastSync: String? {
        repo.lastSyncedAt.map { "\(formatDay($0)), \(formatTime($0))" }
    }

    private var status: (title: String, detail: String?) {
        let pending = repo.pendingChanges
        switch repo.syncStatus {
        case .syncing: return ("Sincronizando…", nil)
        case .offline: return ("Sin conexión", "Se reintenta solo.")
        case .error: return ("El servidor no respondió bien", "Se reintenta solo.")
        case .idle where pending > 0:
            return ("\(pending) \(plural(pending, "cambio pendiente", "cambios pendientes"))", nil)
        case .idle:
            guard let lastSync else { return ("Todavía no se sincroniza", nil) }
            return ("Al día", lastSync)
        }
    }

    var body: some View {
        let status = self.status
        VStack(alignment: .leading, spacing: 12) {
            ListCard {
                HStack(spacing: 12) {
                    AppIcon(.cloud, color: c.ink)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(status.title)
                            .font(.text(17))
                            .foregroundStyle(c.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        if let detail = status.detail {
                            Text(detail).font(.text(13)).foregroundStyle(c.ink2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    TextAction(label: "Sincronizar", colorKey: \.ink, weight: .semibold, size: 15,
                               action: repo.syncStatus == .syncing ? nil : { Task { await repo.sync() } })
                        .fixedSize()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(minHeight: 68)
            }
            if let issue = repo.syncIssue {
                NoteBox(issue, kind: .warning)
            }
        }
    }
}

/// The themes as small previews, in the light or dark mode being used.
private struct ThemePicker: View {
    let selected: AppTheme
    let dark: Bool
    let onSelect: (AppTheme) -> Void
    @Environment(\.colors) private var c

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Tema").font(.text(17)).foregroundStyle(c.ink)
                Spacer(minLength: 8)
                Text(selected.label).font(.text(17)).foregroundStyle(c.ink2)
            }
            .accessibilityHidden(true)
            HStack(alignment: .top, spacing: 8) {
                ForEach(AppTheme.allCases) { theme in option(theme) }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private func option(_ theme: AppTheme) -> some View {
        let on = theme == selected
        return Pressable(action: { if !on { tick(); onSelect(theme) } }, label: "Tema \(theme.label)") {
            VStack(spacing: 6) {
                ThemePreview(colors: theme.colors(dark: dark))
                    .padding(3)
                    .overlay(RoundedRectangle(cornerRadius: 15)
                        .strokeBorder(on ? c.ink : .clear, lineWidth: 2))
                Text(theme.label)
                    .font(.text(11, on ? .semibold : .medium))
                    .foregroundStyle(on ? c.ink : c.ink2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
        }
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A list, a chart line and a chosen chip, as a theme draws them.
private struct ThemePreview: View {
    let colors: AppColors
    @Environment(\.colors) private var c

    var body: some View {
        VStack(spacing: 6) {
            VStack(spacing: 5) {
                bar(colors.ink)
                bar(colors.ink3)
            }
            .padding(6)
            .background(colors.surface, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                if colors.container == .outlined {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(colors.outline ?? colors.line, lineWidth: 1)
                }
            }
            .overlay(alignment: .bottom) {
                if colors.container == .plain { Rectangle().fill(colors.line).frame(height: 1) }
            }
            Capsule().fill(colors.sensor).frame(height: 3).padding(.horizontal, 4)
            Capsule()
                .fill(colors.select)
                .overlay(Capsule().strokeBorder(colors.selectEdge ?? .clear, lineWidth: 1))
                .frame(height: 12)
        }
        .padding(5)
        .frame(maxWidth: .infinity)
        .frame(height: 72)
        .background(colors.bg, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(c.control.opacity(0.5), lineWidth: 1))
    }

    private func bar(_ color: Color) -> some View {
        Capsule().fill(color).frame(maxWidth: .infinity).frame(height: 3)
    }
}
