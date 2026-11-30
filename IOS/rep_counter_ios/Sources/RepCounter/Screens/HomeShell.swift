import SwiftUI

/// Rutinas · Ejercicios · Historial · Progreso, under a floating bar.
struct HomeShell: View {
    @Bindable private var router = Router.shared

    var body: some View {
        ZStack {
            // All four stay alive, like an IndexedStack, so each keeps its
            // scroll position and filters.
            tab(0) { RoutinesTab() }
            tab(1) { CatalogTab() }
            tab(2) { HistoryTab() }
            tab(3) { ProgressTab() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            GeometryReader { geo in
                FloatingTabBar(selected: $router.homeTab)
                    // 24 from the edge of the screen, a little into the home
                    // indicator's area; 12 on phones without one.
                    .padding(.bottom, geo.safeAreaInsets.bottom > 0 ? -10 : 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
        }
    }

    private func tab(_ index: Int, @ViewBuilder content: () -> some View) -> some View {
        let on = router.homeTab == index
        return content()
            .opacity(on ? 1 : 0)
            .allowsHitTesting(on)
            .accessibilityHidden(!on)
    }
}

/// Translucent capsule; opaque with Reduce Transparency or more contrast.
private struct FloatingTabBar: View {
    @Binding var selected: Int
    @Environment(\.colors) private var c
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private static let items: [(label: String, icon: AppIconKind)] = [
        ("Rutinas", .list), ("Ejercicios", .dumbbellFill), ("Historial", .history), ("Progreso", .trend),
    ]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<Self.items.count, id: \.self) { item($0) }
        }
        .padding(4)
        .frame(maxWidth: 420)
        .frame(height: 64)
        .background { glass }
        .contentShape(Capsule())
        .padding(.horizontal, kGutter)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
    }

    private func item(_ index: Int) -> some View {
        let on = index == selected
        let ink = on ? c.ink : c.ink2
        return Pressable(action: { selected = index }) {
            VStack(spacing: 2) {
                AppIcon(Self.items[index].icon, color: ink, strokeWidth: on ? 2.4 : 1.75)
                Text(Self.items[index].label)
                    .font(.text(11, .semibold))
                    .foregroundStyle(ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(on ? c.ink.opacity(c.isDark ? 0.14 : 0.08) : .clear, in: Capsule())
        }
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var glass: some View {
        let opaque = reduceTransparency || contrast == .increased
        return ZStack {
            if opaque {
                Capsule().fill(c.elevated)
            } else {
                Capsule().fill(.ultraThinMaterial)
                Capsule().fill(c.elevated.opacity(c.isDark ? 0.76 : 0.74))
            }
            Capsule().strokeBorder(opaque ? c.control : c.ink.opacity(c.isDark ? 0.16 : 0.1), lineWidth: 1)
        }
        .shadow(color: .black.opacity(c.isDark ? 0.5 : 0.14), radius: 12, y: 8)
    }
}

/// Header of the tabs: sensor and settings at the top right, and the large
/// title under them with an optional action.
struct TabHeader<Trailing: View>: View {
    let title: String
    let trailing: Trailing
    @Environment(\.colors) private var c

    init(title: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.trailing = trailing()
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                SensorBadge()
                RoundButton(.settings, label: "Ajustes", background: c.surface) { Router.shared.push(.settings) }
            }
            .frame(height: 44)
            HStack(spacing: 12) {
                ScreenTitle(title)
                trailing
            }
            .frame(minHeight: 44)
        }
        .padding(.horizontal, kGutter)
        .padding(.bottom, 12)
    }
}

extension TabHeader where Trailing == EmptyView {
    init(title: String) {
        self.init(title: title, trailing: { EmptyView() })
    }
}
