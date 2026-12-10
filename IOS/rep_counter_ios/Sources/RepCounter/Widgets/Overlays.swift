// Dialogs, bottom sheets and the snackbar, over the whole app.

import SwiftUI

@MainActor
@Observable
final class OverlayCenter {
    static let shared = OverlayCenter()

    struct Presented: Identifiable {
        let id: UUID
        let content: AnyView
        let dismiss: () -> Void
    }

    struct Snack: Identifiable, Equatable {
        let id = UUID()
        let text: String
    }

    var dialog: Presented?
    var sheet: Presented?
    var snack: Snack?

    /// Shows a dialog built by `build`, which receives the function that
    /// closes it with a result. Tapping outside closes it with nil, and so
    /// does presenting another one.
    func dialog<T>(_ build: (@escaping (T?) -> Void) -> AnyView) async -> T? {
        await present(\.dialog, .easeOut(duration: 0.15), build)
    }

    /// Same as `dialog`, as a sheet from the bottom.
    func sheet<T>(_ build: (@escaping (T?) -> Void) -> AnyView) async -> T? {
        await present(\.sheet, .easeOut(duration: 0.25), build)
    }

    private func present<T>(_ slot: ReferenceWritableKeyPath<OverlayCenter, Presented?>, _ animation: Animation,
                            _ build: (@escaping (T?) -> Void) -> AnyView) async -> T? {
        await withCheckedContinuation { continuation in
            let id = UUID()
            var done = false
            let finish: (T?) -> Void = { [weak self] value in
                guard !done else { return }
                done = true
                if let self, self[keyPath: slot]?.id == id {
                    withAnimation(animation) { self[keyPath: slot] = nil }
                }
                continuation.resume(returning: value)
            }
            self[keyPath: slot]?.dismiss()
            withAnimation(animation) {
                self[keyPath: slot] = Presented(id: id, content: build(finish), dismiss: { finish(nil) })
            }
        }
    }

    func showMessage(_ text: String) {
        let snack = Snack(text: text)
        withAnimation(.easeOut(duration: 0.2)) { self.snack = snack }
        AccessibilityNotification.Announcement(text).post()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard self?.snack?.id == snack.id else { return }
            withAnimation(.easeIn(duration: 0.2)) { self?.snack = nil }
        }
    }
}

/// Asks before leaving a screen with unsaved or in-progress work, or before
/// something that cannot be undone (`destructive`).
@MainActor
func confirm(title: String, message: String, confirmLabel: String, cancelLabel: String = "Cancelar",
             destructive: Bool = false) async -> Bool {
    let result: Bool? = await OverlayCenter.shared.dialog { finish in
        AnyView(AppDialog(title: title, stacked: true) {
            Text(message)
                .font(.text(15))
                .modifier(InkColor(\.ink2))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        } actions: {
            if destructive {
                DestructiveButton(confirmLabel, height: 44, solid: true) { finish(true) }
            } else {
                PrimaryButton(confirmLabel, height: 44) { finish(true) }
            }
            SecondaryButton(cancelLabel, height: 44) { finish(false) }
        })
    }
    return result ?? false
}

@MainActor
func showMessage(_ text: String) { OverlayCenter.shared.showMessage(text) }

/// Light haptic tick, used when a rep lands or a timer ends.
@MainActor
func tick() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }

/// Applies a color from the theme. Handy where the environment is not
/// otherwise at hand.
struct InkColor: ViewModifier {
    let key: KeyPath<AppColors, Color>
    @Environment(\.colors) private var c

    init(_ key: KeyPath<AppColors, Color>) { self.key = key }

    func body(content: Content) -> some View { content.foregroundStyle(c[keyPath: key]) }
}

/// Alert: centered title, content and actions, side by side or `stacked`.
struct AppDialog<Content: View, Actions: View>: View {
    let title: String
    let stacked: Bool
    let content: Content
    let actions: Actions
    @Environment(\.colors) private var c

    init(title: String, stacked: Bool = false, @ViewBuilder content: () -> Content,
         @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.stacked = stacked
        self.content = content()
        self.actions = actions()
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.text(17, .semibold))
                .foregroundStyle(c.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
            content
            let layout = stacked
                ? AnyLayout(VStackLayout(spacing: 8))
                : AnyLayout(HStackLayout(spacing: 8))
            layout { actions }
                .frame(maxWidth: .infinity)
                .padding(.top, 20)
        }
        .padding(EdgeInsets(top: 24, leading: 20, bottom: 20, trailing: 20))
        .frame(maxWidth: 300)
        .background {
            RoundedRectangle(cornerRadius: 24)
                .fill(c.elevated)
                .shadow(color: .black.opacity(0.18), radius: 16, y: 8)
                .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(c.outline ?? .clear, lineWidth: 1) }
        }
        .padding(.horizontal, kGutter)
    }
}

/// Draws the current dialog, sheet and snackbar over the app.
struct OverlayHost: View {
    @Environment(\.colors) private var c
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let center = OverlayCenter.shared

    var body: some View {
        ZStack {
            if let sheet = center.sheet {
                scrim(sheet.dismiss)
                SheetPanel(content: sheet.content, dismiss: sheet.dismiss)
                    .id(sheet.id)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                    .zIndex(1)
            }
            if let dialog = center.dialog {
                scrim(dialog.dismiss)
                    .zIndex(2)
                OverlayScroll(alignment: .center, dismiss: dialog.dismiss) {
                    dialog.content
                        .accessibilityElement(children: .contain)
                        .accessibilityAddTraits(.isModal)
                        .accessibilityAction(.escape) { dialog.dismiss() }
                }
                .id(dialog.id)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.95)))
                .zIndex(3)
            }
            if let snack = center.snack {
                VStack {
                    Spacer()
                    Text(snack.text)
                        .font(.text(15, .medium))
                        .foregroundStyle(c.bg)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                        .background(c.ink, in: RoundedRectangle(cornerRadius: 14))
                        .padding(.horizontal, kGutter)
                        .padding(.bottom, overTabBar ? 92 : 12)
                        .onTapGesture { center.snack = nil }
                }
                .id(snack.id)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                .zIndex(4)
            }
        }
    }

    /// The floating bar is on screen only at the bottom of the home stack.
    private var overTabBar: Bool {
        Router.shared.root == .home && Router.shared.path.isEmpty
    }

    private func scrim(_ dismiss: @escaping () -> Void) -> some View {
        c.scrim
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture(perform: dismiss)
            .accessibilityHidden(true)
            .transition(.opacity)
    }
}

/// Holds a sheet or dialog at its natural size and scrolls only when the
/// height is too short for it (landscape, keyboard). Content with its own
/// ScrollView still gets a finite height, so it keeps pinning its actions.
private struct OverlayScroll<Content: View>: View {
    let alignment: Alignment
    let dismiss: () -> Void
    let content: Content

    init(alignment: Alignment, dismiss: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.alignment = alignment
        self.dismiss = dismiss
        self.content = content()
    }

    var body: some View {
        GeometryReader { geo in
            ScrollView(showsIndicators: false) {
                FiniteHeight(limit: max(geo.size.height - 8, 340)) { content }
                    .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: alignment)
                    .background {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture(perform: dismiss)
                            .accessibilityHidden(true)
                    }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollClipDisabled()
        }
    }
}

/// Proposes `limit` as the height instead of a ScrollView's open one.
private struct FiniteHeight: Layout {
    let limit: CGFloat

    private func finite(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: proposal.width, height: limit)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(finite(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: limit))
    }
}

/// Bottom sheet: grabber, side margins and background. It closes by tapping
/// outside or pulling the grabber down.
private struct SheetPanel: View {
    let content: AnyView
    let dismiss: () -> Void
    @Environment(\.colors) private var c
    @State private var pull: CGFloat = 0

    var body: some View {
        OverlayScroll(alignment: .bottom, dismiss: dismiss) {
            content
                .padding(EdgeInsets(top: 28, leading: kGutter, bottom: 12, trailing: kGutter))
                .frame(maxWidth: .infinity)
                .background {
                    // Taller than the content, to cover the bottom safe area.
                    UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28)
                        .fill(c.elevated)
                        .shadow(color: .black.opacity(c.isDark ? 0.5 : 0.12), radius: 16, y: -8)
                        .overlay {
                            UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28)
                                .strokeBorder(c.outline ?? .clear, lineWidth: 1)
                        }
                        .padding(.bottom, -400)
                        .contentShape(Rectangle())
                }
                .overlay(alignment: .top) { grabber }
                .offset(y: pull)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape, dismiss)
        }
    }

    private var grabber: some View {
        Capsule()
            .fill(c.control)
            .frame(width: 36, height: 5)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .center)
            .frame(height: 28, alignment: .top)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(coordinateSpace: .global)
                    .onChanged { pull = max(0, $0.translation.height) }
                    .onEnded { drag in
                        if drag.translation.height > 80 || drag.predictedEndTranslation.height > 200 {
                            dismiss()
                        } else {
                            withAnimation(.easeOut(duration: 0.2)) { pull = 0 }
                        }
                    }
            )
            .accessibilityElement()
            .accessibilityLabel("Cerrar")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { dismiss() }
    }
}

/// Error under a field of a dialog.
private struct FieldError: View {
    let text: String
    @Environment(\.colors) private var c

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            AppIcon(.warning, size: 16, color: c.red)
            Text(text).font(.text(13)).foregroundStyle(c.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Typed numbers

/// What the weight dialog returns. Nil from `askWeight` means cancelled, so
/// body weight needs its own case.
enum WeightEntry {
    case kg(Double)
    case bodyweight

    var kg: Double? {
        if case .kg(let v) = self { return v }
        return nil
    }
}

/// "22,75" or "22.75" → 22.75. Nil when it is not a number.
func parseDecimal(_ text: String) -> Double? {
    let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
    guard !t.isEmpty, let v = Double(t), v.isFinite else { return nil }
    return v
}

/// Types an exact weight, in kg or lb (a switch next to the field, which
/// converts what is typed). Empty or 0 is body weight. Nil if cancelled.
@MainActor
func askWeight(initial: Double?, maxKg: Double) async -> WeightEntry? {
    await OverlayCenter.shared.dialog { finish in
        AnyView(WeightDialog(initialKg: initial, maxKg: maxKg, finish: finish))
    }
}

private struct WeightDialog: View {
    let initialKg: Double?
    let maxKg: Double
    let finish: (WeightEntry?) -> Void
    @Environment(\.colors) private var c
    @AppStorage(WeightUnit.storageKey) private var unit: WeightUnit = .kg
    @State private var text: String?
    @State private var error: String?
    @FocusState private var focused: Bool

    private var current: String { text ?? initialKg.map { unit.format(kg: $0) } ?? "" }

    /// What is typed, in kg. Nil when empty, zero or not a number.
    private var typedKg: Double? {
        guard let v = parseDecimal(current), v > 0 else { return nil }
        return unit.toKg(v)
    }

    private func save() {
        if current.trimmingCharacters(in: .whitespaces).isEmpty { return finish(.bodyweight) }
        guard let v = parseDecimal(current), v >= 0 else {
            error = "Escribe un número, por ejemplo 22,5."
            return
        }
        if v == 0 { return finish(.bodyweight) }
        let kg = unit.toKg(v)
        if kg > maxKg {
            error = "El máximo es \(formatWeightBoth(maxKg, first: unit))."
            return
        }
        finish(.kg(kg))
    }

    /// Swaps the unit and rewrites the typed number in it: 5 kg → 11 lb.
    private func switchUnit(to new: WeightUnit) {
        guard new != unit else { return }
        if let kg = typedKg { text = new.format(kg: kg) }
        error = nil
        unit = new
    }

    var body: some View {
        let binding = Binding(get: { current }, set: { text = $0; error = nil })
        AppDialog(title: "Peso") {
            VStack(spacing: 10) {
                TabSwitch(tabs: [WeightUnit.kg, .lb], selected: unit, label: \.rawValue,
                          spoken: { $0 == .kg ? "En kilos" : "En libras" },
                          onSelect: { switchUnit(to: $0) })
                HStack(spacing: 8) {
                    TextField("", text: binding, prompt: Text("Corporal").foregroundStyle(c.ink3))
                        .keyboardType(.decimalPad)
                        .focused($focused)
                        .onSubmit(save)
                        .accessibilityLabel("Peso en \(unit == .kg ? "kilos" : "libras")")
                    if error == nil, let kg = typedKg {
                        // The same weight in the other unit, as it is typed.
                        Text("= \(unit.other.format(kg: kg)) \(unit.other.rawValue)")
                            .foregroundStyle(c.ink2)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .modifier(FieldBox(focused: focused, error: error != nil))
                if let error {
                    FieldError(text: error)
                } else {
                    Text("Déjalo vacío para peso corporal.").font(.text(13)).foregroundStyle(c.ink2)
                }
            }
            .padding(.top, 4)
        } actions: {
            SecondaryButton("Cancelar", height: 44) { finish(nil) }
            PrimaryButton("Guardar", height: 44, action: save)
        }
        .onAppear {
            // Straight to the keyboard, with the old value ready to replace.
            focused = true
            DispatchQueue.main.async {
                UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
            }
        }
    }
}

/// Types a whole number, such as the reps of a set. Nil if cancelled.
@MainActor
func askCount(title: String, initial: Int, min: Int, max: Int) async -> Int? {
    await OverlayCenter.shared.dialog { finish in
        AnyView(NumberDialog(
            title: title,
            unit: nil,
            initial: "\(initial)",
            hint: "0",
            note: nil,
            keyboard: .numberPad,
            validate: { text in
                guard let v = Int(text.trimmingCharacters(in: .whitespaces)) else {
                    return .failure("Escribe un número entero.")
                }
                if v < min || v > max { return .failure("Tiene que estar entre \(min) y \(max).") }
                return .success(v)
            },
            finish: finish
        ))
    }
}

/// Result of checking what was typed: the value, or why it is wrong.
enum NumberCheck<T> {
    case success(T)
    case failure(String)
}

private struct NumberDialog<T>: View {
    let title: String
    let unit: String?
    let initial: String
    let hint: String
    let note: String?
    let keyboard: UIKeyboardType
    let validate: (String) -> NumberCheck<T>
    let finish: (T?) -> Void
    @Environment(\.colors) private var c
    @State private var text: String?
    @State private var error: String?
    @FocusState private var focused: Bool

    private func save() {
        switch validate(text ?? initial) {
        case .success(let v): finish(v)
        case .failure(let message): error = message
        }
    }

    var body: some View {
        let binding = Binding(get: { text ?? initial }, set: { text = $0; error = nil })
        AppDialog(title: title) {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    TextField("", text: binding, prompt: Text(hint).foregroundStyle(c.ink3))
                        .keyboardType(keyboard)
                        .focused($focused)
                        .onSubmit(save)
                        .accessibilityLabel(title)
                    if let unit { Text(unit).foregroundStyle(c.ink2) }
                }
                .modifier(FieldBox(focused: focused, error: error != nil))
                if let error {
                    FieldError(text: error)
                } else if let note {
                    Text(note).font(.text(13)).foregroundStyle(c.ink2)
                }
            }
            .padding(.top, 4)
        } actions: {
            SecondaryButton("Cancelar", height: 44) { finish(nil) }
            PrimaryButton("Guardar", height: 44, action: save)
        }
        .onAppear {
            // Straight to the keyboard, with the old value ready to replace.
            focused = true
            DispatchQueue.main.async {
                UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
            }
        }
    }
}
