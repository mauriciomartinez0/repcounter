import SwiftUI

/// Rutinas · Ejercicios · Historial · Progreso, under a floating bar; a
/// trainer has Clientes first.
struct HomeShell: View {
    @Bindable private var router = Router.shared
    @Environment(AuthController.self) private var auth
    @Environment(WorkoutCenter.self) private var workouts
    @State private var placed = false

    var body: some View {
        let tabs = HomeTab.visible(for: auth.user)
        ZStack {
            // All of them stay alive, like an IndexedStack, so each keeps its
            // scroll position and filters.
            if tabs.contains(.clients) { tab(.clients) { ClientsTab() } }
            tab(.routines) { RoutinesTab() }
            tab(.exercises) { CatalogTab() }
            tab(.history) { HistoryTab() }
            tab(.progress) { ProgressTab() }
        }
        // The last rows clear the workouts pill too, when it shows.
        .environment(\.tabBarInset, kTabBarInset + (workouts.workouts.isEmpty ? 0 : kWorkoutsPillSpace))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            GeometryReader { geo in
                VStack(spacing: 8) {
                    // The way back to the workouts in progress, if any.
                    ActiveWorkoutsPill()
                    FloatingTabBar(tabs: tabs, selected: $router.homeTab)
                }
                // 24 from the edge of the screen, a little into the home
                // indicator's area; 12 on phones without one.
                .padding(.bottom, geo.safeAreaInsets.bottom > 0 ? -10 : 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        .onAppear {
            // A trainer lands on the clients, once per arrival at home.
            guard !placed else { return }
            placed = true
            if tabs.first == .clients && router.path.isEmpty { router.homeTab = .clients }
        }
        .onChange(of: tabs) { _, new in
            // Trainer mode turned on (Clientes appears) or off (it goes).
            if !new.contains(router.homeTab) { router.homeTab = .routines }
        }
    }

    private func tab(_ id: HomeTab, @ViewBuilder content: () -> some View) -> some View {
        let on = router.homeTab == id
        return content()
            .opacity(on ? 1 : 0)
            .allowsHitTesting(on)
            .accessibilityHidden(!on)
    }
}

/// Height the workouts pill and its gap add over the tab bar.
private let kWorkoutsPillSpace: CGFloat = 52

private struct TabBarInsetKey: EnvironmentKey {
    static let defaultValue = kTabBarInset
}

extension EnvironmentValues {
    /// Space the home tabs leave under their last row: the floating tab bar
    /// and, while there are workouts in progress, the pill above it.
    var tabBarInset: CGFloat {
        get { self[TabBarInsetKey.self] }
        set { self[TabBarInsetKey.self] = newValue }
    }
}

extension View {
    /// Leaves room under a home tab's scroll content for the floating bar
    /// (see `tabBarInset`).
    func tabBarMargin() -> some View { modifier(TabBarMargin()) }
}

private struct TabBarMargin: ViewModifier {
    @Environment(\.tabBarInset) private var inset

    func body(content: Content) -> some View {
        content.contentMargins(.bottom, inset, for: .scrollContent)
    }
}

/// Glass capsule (Liquid Glass from iOS 26, blur before that); opaque with
/// Reduce Transparency or more contrast.
private struct FloatingTabBar: View {
    let tabs: [HomeTab]
    @Binding var selected: HomeTab
    @Environment(\.colors) private var c
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selection

    var body: some View {
        HStack(spacing: 0) {
            ForEach(tabs, id: \.self) { item($0) }
        }
        .padding(4)
        .frame(maxWidth: 420)
        .frame(height: 64)
        .contentShape(Capsule())
        .modifier(BarGlass(opaque: reduceTransparency || contrast == .increased))
        .animation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.2), value: selected)
        .padding(.horizontal, kGutter)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
    }

    private func item(_ tab: HomeTab) -> some View {
        let on = tab == selected
        let ink = on && c.tintsSelection ? c.selectInk : c.ink
        return Pressable(action: { selected = tab }) {
            VStack(spacing: 2) {
                AppIcon(tab.icon, color: ink, strokeWidth: on ? 2.4 : 1.75)
                Text(tab.label)
                    .font(.text(tabs.count > 4 ? 10.5 : 11, .semibold))
                    .foregroundStyle(ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if on {
                    Capsule()
                        .fill(c.tintsSelection ? c.select : c.ink.opacity(c.isDark ? 0.16 : 0.08))
                        .overlay(Capsule().strokeBorder(c.selectEdge ?? .clear, lineWidth: 1.5))
                        .matchedGeometryEffect(id: "selected", in: selection)
                }
            }
        }
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct BarGlass: ViewModifier {
    let opaque: Bool
    @Environment(\.colors) private var c

    func body(content: Content) -> some View {
        if opaque {
            content
                .background(c.elevated, in: Capsule())
                .overlay(Capsule().strokeBorder(c.control, lineWidth: 1))
        } else if #available(iOS 26.0, macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(c.isDark ? 0.16 : 0.5), lineWidth: 0.75))
                .shadow(color: .black.opacity(c.isDark ? 0.4 : 0.12), radius: 12, y: 8)
        }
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
                RoundButton(.settings, label: "Ajustes", background: c.raised) { Router.shared.push(.settings) }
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
