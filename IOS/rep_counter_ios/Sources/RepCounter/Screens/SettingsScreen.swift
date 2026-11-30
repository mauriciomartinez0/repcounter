import SwiftUI

struct SettingsScreen: View {
    @Environment(GymRepository.self) private var repo
    @Environment(AuthController.self) private var auth
    @Environment(SettingsController.self) private var settings
    @Environment(SensorService.self) private var sensor
    @Environment(\.colors) private var c

    /// Tries to upload pending changes first; if some cannot go up, asks
    /// before deleting them along with this phone's copy of the account.
    private func signOut() async {
        if repo.pendingChanges > 0 { await repo.sync() }
        let pending = repo.pendingChanges
        if pending > 0 {
            let ok = await confirm(
                title: "¿Cerrar sesión sin subir todo?",
                message: "Hay \(pending) \(plural(pending, "cambio", "cambios")) que todavía no "
                    + "\(plural(pending, "llegó", "llegaron")) al servidor, probablemente por falta de internet. "
                    + "Si cierras sesión ahora, \(plural(pending, "se pierde", "se pierden")).",
                confirmLabel: "Cerrar sesión",
                destructive: true
            )
            if !ok { return }
        }
        sensor.cancel()
        repo.discardUserData()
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
                        }
                    }
                    section("Cuenta") {
                        ListCard {
                            accountRow("Nombre", auth.user?.name ?? "—")
                            RowDivider()
                            accountRow("Correo", auth.user?.email ?? "—", size: 15)
                        }
                    }
                    section("Sincronización") { SyncStatusCard() }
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
