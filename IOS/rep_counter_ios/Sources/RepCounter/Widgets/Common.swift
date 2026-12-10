// Building blocks shared by the screens: 20 side margin, 56 buttons (44
// compact), radius 16, 52 rows and fields, 44 minimum touch target.

import SwiftUI

/// Small field or stat label ("Peso usado").
struct AppLabel: View {
    let text: String
    var color: Color?
    var size: CGFloat = 13
    var alignment: TextAlignment = .leading
    @Environment(\.colors) private var c

    init(_ text: String, color: Color? = nil, size: CGFloat = 13, alignment: TextAlignment = .leading) {
        self.text = text
        self.color = color
        self.size = size
        self.alignment = alignment
    }

    var body: some View {
        Text(text)
            .font(.text(size, .medium))
            .foregroundStyle(color ?? c.ink2)
            .multilineTextAlignment(alignment)
    }
}

/// Tap target without effects; a change of opacity acknowledges the press.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.linear(duration: 0.08), value: configuration.isPressed)
    }
}

struct Pressable<Content: View>: View {
    let action: (() -> Void)?
    var label: String?
    @ViewBuilder let content: Content

    init(action: (() -> Void)?, label: String? = nil, @ViewBuilder content: () -> Content) {
        self.action = action
        self.label = label
        self.content = content()
    }

    var body: some View {
        let button = Button { action?() } label: { content }
            .buttonStyle(PressableStyle())
            .disabled(action == nil)
        if let label {
            button.accessibilityLabel(label)
        } else {
            button
        }
    }
}

/// Corner radius of a button by its height: 16, or 14 when compact.
func buttonRadius(_ height: CGFloat) -> CGFloat { height >= 56 ? kRadius : 14 }

struct PrimaryButton: View {
    let label: String
    var height: CGFloat = 56
    var fontSize: CGFloat
    var busy = false
    let action: (() -> Void)?
    @Environment(\.colors) private var c

    init(_ label: String, height: CGFloat = 56, fontSize: CGFloat? = nil, busy: Bool = false,
         action: (() -> Void)?) {
        self.label = label
        self.height = height
        self.fontSize = fontSize ?? (height < 56 ? 15 : 17)
        self.busy = busy
        self.action = action
    }

    var body: some View {
        Pressable(action: action != nil && !busy ? action : nil) {
            ZStack {
                if busy {
                    ProgressView().tint(c.btnInk)
                } else {
                    Text(label)
                        .font(.text(fontSize, .semibold))
                        .foregroundStyle(c.btnInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 12)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(c.btnBg, in: RoundedRectangle(cornerRadius: buttonRadius(height)))
            .opacity(action == nil ? 0.4 : 1)
        }
        .accessibilityLabel(busy ? "\(label), cargando" : label)
    }
}

struct SecondaryButton: View {
    let label: String
    var height: CGFloat = 56
    var fontSize: CGFloat
    var icon: AppIconKind?
    let action: (() -> Void)?
    @Environment(\.colors) private var c

    init(_ label: String, height: CGFloat = 56, fontSize: CGFloat? = nil, icon: AppIconKind? = nil,
         action: (() -> Void)?) {
        self.label = label
        self.height = height
        self.fontSize = fontSize ?? (height < 56 ? 15 : 17)
        self.icon = icon
        self.action = action
    }

    var body: some View {
        Pressable(action: action) {
            HStack(spacing: 8) {
                if let icon { AppIcon(icon, size: 20, color: c.ink) }
                Text(label)
                    .font(.text(fontSize, .semibold))
                    .foregroundStyle(c.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(c.fill, in: RoundedRectangle(cornerRadius: buttonRadius(height)))
            .opacity(action == nil ? 0.4 : 1)
        }
    }
}

/// Red button: tinted, or `solid` to confirm something that cannot be undone.
struct DestructiveButton: View {
    let label: String
    var height: CGFloat
    var solid: Bool
    let action: (() -> Void)?
    @Environment(\.colors) private var c

    init(_ label: String, height: CGFloat = 56, solid: Bool = false, action: (() -> Void)?) {
        self.label = label
        self.height = height
        self.solid = solid
        self.action = action
    }

    var body: some View {
        Pressable(action: action) {
            Text(label)
                .font(.text(height < 56 ? 15 : 17, .semibold))
                .foregroundStyle(solid ? c.redInk : c.red)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .background(solid ? c.red : c.redTint, in: RoundedRectangle(cornerRadius: buttonRadius(height)))
                .opacity(action == nil ? 0.4 : 1)
        }
    }
}

/// 44 px compact button for secondary actions in a row ("Editar").
struct SmallButton: View {
    let label: String
    let action: (() -> Void)?
    @Environment(\.colors) private var c

    init(_ label: String, action: (() -> Void)?) {
        self.label = label
        self.action = action
    }

    var body: some View {
        Pressable(action: action) {
            Text(label)
                .font(.text(15, .semibold))
                .foregroundStyle(c.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 16)
                .frame(height: 44)
                .background(c.fill, in: RoundedRectangle(cornerRadius: 14))
                .opacity(action == nil ? 0.4 : 1)
        }
    }
}

/// A plain text action ("¿La olvidaste?", "Cancelar").
struct TextAction: View {
    let label: String
    var color: Color?
    var colorKey: KeyPath<AppColors, Color>?
    var weight: TextWeight = .semibold
    var size: CGFloat = 15
    var underline = false
    let action: (() -> Void)?
    @Environment(\.colors) private var c

    init(label: String, color: Color? = nil, colorKey: KeyPath<AppColors, Color>? = nil,
         weight: TextWeight = .semibold, size: CGFloat = 15, underline: Bool = false,
         action: (() -> Void)?) {
        self.label = label
        self.color = color
        self.colorKey = colorKey
        self.weight = weight
        self.size = size
        self.underline = underline
        self.action = action
    }

    var body: some View {
        let ink = color ?? colorKey.map { c[keyPath: $0] } ?? c.ink2
        Pressable(action: action) {
            Text(label)
                .font(.text(size, weight))
                .underline(underline, color: ink)
                .foregroundStyle(ink)
                .frame(minWidth: 44, minHeight: 44)
                .opacity(action == nil ? 0.4 : 1)
        }
    }
}

/// Field look shared by AppTextField and the number dialogs.
struct FieldBox: ViewModifier {
    let focused: Bool
    var error = false
    @Environment(\.colors) private var c

    init(focused: Bool, error: Bool = false) {
        self.focused = focused
        self.error = error
    }

    func body(content: Content) -> some View {
        content
            .font(.text(17))
            .foregroundStyle(c.ink)
            .tint(c.ink)
            .padding(.horizontal, 16)
            .frame(height: 52)
            .background(c.surface, in: RoundedRectangle(cornerRadius: kFieldRadius))
            .overlay(
                RoundedRectangle(cornerRadius: kFieldRadius)
                    .strokeBorder(error ? c.red : (focused ? c.ink : c.control),
                                  lineWidth: error || focused ? 2 : 1)
            )
    }
}

struct AppTextField<Trailing: View>: View {
    let label: String
    let hint: String
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    var secure = false
    var keyboard: UIKeyboardType = .default
    var contentType: UITextContentType?
    var capitalization: TextInputAutocapitalization = .sentences
    var submitLabel: SubmitLabel = .return
    var onSubmit: () -> Void = {}
    @ViewBuilder var trailing: Trailing
    @Environment(\.colors) private var c

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                AppLabel(label)
                Spacer(minLength: 0)
                trailing
            }
            .frame(minHeight: 16)
            Group {
                if secure {
                    SecureField("", text: $text, prompt: Text(hint).foregroundStyle(c.ink3))
                } else {
                    TextField("", text: $text, prompt: Text(hint).foregroundStyle(c.ink3))
                }
            }
            .focused(focus)
            .keyboardType(keyboard)
            .textContentType(contentType)
            .textInputAutocapitalization(capitalization)
            .accessibilityLabel(label)
            .autocorrectionDisabled(secure || keyboard == .emailAddress)
            .submitLabel(submitLabel)
            .onSubmit(onSubmit)
            .modifier(FieldBox(focused: focus.wrappedValue))
        }
    }
}

extension AppTextField where Trailing == EmptyView {
    init(label: String, hint: String, text: Binding<String>, focus: FocusState<Bool>.Binding,
         secure: Bool = false, keyboard: UIKeyboardType = .default, contentType: UITextContentType? = nil,
         capitalization: TextInputAutocapitalization = .sentences, submitLabel: SubmitLabel = .return,
         onSubmit: @escaping () -> Void = {}) {
        self.init(label: label, hint: hint, text: text, focus: focus, secure: secure, keyboard: keyboard,
                  contentType: contentType, capitalization: capitalization, submitLabel: submitLabel,
                  onSubmit: onSubmit, trailing: { EmptyView() })
    }
}

/// Search field used in the catalog and the pickers.
struct SearchField: View {
    @Binding var text: String
    var hint: String
    @FocusState private var focused: Bool
    @Environment(\.colors) private var c

    init(text: Binding<String>, hint: String = "Buscar ejercicio") {
        _text = text
        self.hint = hint
    }

    var body: some View {
        HStack(spacing: 10) {
            AppIcon(.search, size: 20, color: c.ink2)
            TextField("", text: $text, prompt: Text(hint).foregroundStyle(c.ink3))
                .font(.text(17))
                .foregroundStyle(c.ink)
                .tint(c.ink)
                .focused($focused)
                .submitLabel(.search)
                .accessibilityLabel(hint)
            if !text.isEmpty {
                Pressable(action: { text = "" }, label: "Borrar la búsqueda") {
                    AppIcon(.close, size: 18, color: c.ink3).frame(width: 44, height: 44)
                }
                .padding(.trailing, -12)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(c.fill, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(focused ? c.ink : .clear, lineWidth: 2))
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
    }
}

/// Sensor pill: "Sensor · 82 %", or "Conectar" with a hollow dot. Tapping it
/// while disconnected opens the connection screen. `background` and `ink`
/// restyle it on the lime counter.
struct SensorBadge: View {
    var interactive: Bool
    private let pillColor: Color?
    var ink: Color?
    @Environment(SensorService.self) private var sensor
    @Environment(\.colors) private var c

    init(interactive: Bool = true, background: Color? = nil, ink: Color? = nil) {
        self.interactive = interactive
        pillColor = background
        self.ink = ink
    }

    var body: some View {
        let connected = sensor.connected
        let battery = connected ? sensor.batteryLevel : nil
        let low = (battery ?? 100) <= 15
        let badge = HStack(spacing: 8) {
            Circle()
                .fill(connected ? c.lime : .clear)
                .overlay(
                    Circle().strokeBorder(connected ? (ink == nil ? c.dotRing ?? c.lime : c.lime) : (ink ?? c.ink2),
                                          lineWidth: 1.5)
                )
                .frame(width: 10, height: 10)
            // "Sensor A16E": which of the gym's sensors this is.
            Text(connected || !interactive
                 ? (sensor.connectedSensor?.shortId.map { "Sensor \($0)" } ?? "Sensor") : "Conectar")
                .font(.text(13, .semibold))
                .foregroundStyle(ink ?? c.ink)
            if let battery {
                BatteryIndicator(level: battery, color: ink)
            }
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(pillColor ?? (low ? c.amberTint : c.raised), in: Capsule())
        .frame(height: 44)
        if interactive && !connected {
            Pressable(action: { Router.shared.push(.connection(then: nil)) }) { badge }
                .accessibilityLabel("Sensor sin conectar")
                .accessibilityHint("Abre la conexión del sensor")
        } else {
            badge
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(connected
                    ? "Sensor " + (sensor.connectedSensor?.shortId.map { "\($0) " } ?? "") + "conectado"
                        + (battery.map { ", batería \($0) por ciento" } ?? "")
                    : "Sensor sin conectar")
        }
    }
}

/// "82 %". At 15 % or less it turns amber and semibold.
struct BatteryIndicator: View {
    let level: Int
    var color: Color?
    @Environment(\.colors) private var c

    init(level: Int, color: Color? = nil) {
        self.level = level
        self.color = color
    }

    var body: some View {
        let low = level <= 15
        Text("\(level) %")
            .font(.text(13, low ? .semibold : .medium))
            .monospacedDigit()
            .foregroundStyle(color ?? (low ? c.amber : c.ink2))
    }
}

struct IconTapTarget: View {
    let icon: AppIconKind
    let label: String
    var color: Color?
    let action: (() -> Void)?

    var body: some View {
        Pressable(action: action, label: label) {
            AppIcon(icon, color: color)
                .frame(width: 48, height: 48)
        }
    }
}

/// Round back button on the left; on the right, optional extras, the sensor
/// pill and an optional action after it.
struct BackHeader<Actions: View, Trailing: View>: View {
    var onBack: (() -> Void)?
    let actions: Actions
    let trailing: Trailing
    @Environment(\.colors) private var c

    init(onBack: (() -> Void)? = nil, @ViewBuilder actions: () -> Actions, @ViewBuilder trailing: () -> Trailing) {
        self.onBack = onBack
        self.actions = actions()
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 8) {
            RoundButton(.back, label: "Volver", background: c.raised) {
                if let onBack { onBack() } else { Router.shared.pop() }
            }
            Spacer(minLength: 0)
            actions
            SensorBadge()
            trailing
        }
        .padding(.horizontal, kGutter)
        .frame(height: 44)
    }
}

extension BackHeader where Actions == EmptyView, Trailing == EmptyView {
    init(onBack: (() -> Void)? = nil) {
        self.init(onBack: onBack, actions: { EmptyView() }, trailing: { EmptyView() })
    }
}

extension BackHeader where Trailing == EmptyView {
    init(onBack: (() -> Void)? = nil, @ViewBuilder actions: () -> Actions) {
        self.init(onBack: onBack, actions: actions, trailing: { EmptyView() })
    }
}

extension BackHeader where Actions == EmptyView {
    @_disfavoredOverload
    init(onBack: (() -> Void)? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.init(onBack: onBack, actions: { EmptyView() }, trailing: trailing)
    }
}

/// "Cancelar · Título · Guardar", with the title centered.
struct ModalHeader: View {
    let title: String
    var onCancel: (() -> Void)?
    var actionLabel: String?
    var onAction: (() -> Void)?
    @Environment(\.colors) private var c

    var body: some View {
        HStack(spacing: 8) {
            TextAction(label: "Cancelar", color: c.ink, weight: .regular, size: 17) {
                if let onCancel { onCancel() } else { Router.shared.pop() }
            }
            .fixedSize()
            .frame(minWidth: 80, alignment: .leading)
            Text(title)
                .font(.text(17, .semibold))
                .foregroundStyle(c.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
            Group {
                if let actionLabel {
                    TextAction(label: actionLabel, color: c.ink, weight: .semibold, size: 17, action: onAction)
                        .fixedSize()
                } else {
                    Color.clear.frame(width: 1, height: 1)
                }
            }
            .frame(minWidth: 80, alignment: .trailing)
        }
        .padding(.horizontal, kGutter)
        .frame(height: 52)
    }
}

/// Outlined chip with an icon.
struct OutlineChip: View {
    let label: String
    var icon: AppIconKind?
    let action: (() -> Void)?
    @Environment(\.colors) private var c

    var body: some View {
        Pressable(action: action) {
            HStack(spacing: 8) {
                if let icon { AppIcon(icon, size: 20, color: c.ink) }
                Text(label).font(.text(15, .medium)).foregroundStyle(c.ink).lineLimit(1)
            }
            .padding(.horizontal, 14)
            .frame(height: 36)
            .overlay(Capsule().strokeBorder(c.control, lineWidth: 1))
            .frame(height: 44)
        }
    }
}

/// Filled chip used for filters and segment choices. Selected chips invert.
struct FillChip: View {
    let label: String
    let selected: Bool
    var icon: AppIconKind?
    var fontSize: CGFloat = 15
    let action: (() -> Void)?
    @Environment(\.colors) private var c

    var body: some View {
        let fg = selected ? c.selectInk : c.ink
        Pressable(action: action) {
            HStack(spacing: 8) {
                if let icon { AppIcon(icon, size: 18, color: fg) }
                Text(label).font(.text(fontSize, .medium)).foregroundStyle(fg).lineLimit(1)
            }
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(selected ? c.select : c.fill, in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? c.selectEdge ?? .clear : .clear, lineWidth: 1.5))
            .frame(height: 44)
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Segmented control. `spoken` replaces the label for screen readers.
struct TabSwitch<Tab: Hashable>: View {
    let tabs: [Tab]
    let selected: Tab
    let label: (Tab) -> String
    let spoken: (Tab) -> String
    let onSelect: (Tab) -> Void
    @Environment(\.colors) private var c

    init(tabs: [Tab], selected: Tab, label: KeyPath<Tab, String>, spoken: ((Tab) -> String)? = nil,
         onSelect: @escaping (Tab) -> Void) {
        self.tabs = tabs
        self.selected = selected
        self.label = { $0[keyPath: label] }
        self.spoken = spoken ?? { $0[keyPath: label] }
        self.onSelect = onSelect
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(tabs, id: \.self) { tab in
                let on = tab == selected
                Pressable(action: { if !on { tick(); onSelect(tab) } }, label: spoken(tab)) {
                    Text(label(tab))
                        .font(.text(15, on ? .semibold : .medium))
                        .foregroundStyle(on ? c.segmentInk : c.ink2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background(on ? c.segment : .clear, in: RoundedRectangle(cornerRadius: 11))
                        .overlay(RoundedRectangle(cornerRadius: 11)
                            .strokeBorder(on ? c.selectEdge ?? .clear : .clear, lineWidth: 1.5))
                        .frame(height: 44)
                }
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(.horizontal, 3)
        .background(c.fill, in: RoundedRectangle(cornerRadius: 14))
    }
}

/// Horizontal row of chips that scrolls past the right edge, as in the
/// designs, while starting aligned with the side margin.
struct ChipRow<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: spacing) { content }
                .padding(.horizontal, kGutter)
        }
    }
}

struct AppCheckbox: View {
    let checked: Bool
    @Environment(\.colors) private var c

    var body: some View {
        Circle()
            .fill(checked ? c.select : .clear)
            .overlay(Circle().strokeBorder(checked ? c.selectEdge ?? c.select : c.control, lineWidth: 1.5))
            .overlay {
                if checked { AppIcon(.check, size: 16, color: c.selectInk, strokeWidth: 3) }
            }
            .frame(width: 24, height: 24)
    }
}

/// 51 × 31 switch in a 44 touch target.
struct AppSwitch: View {
    let value: Bool
    var label: String?
    let onChanged: (Bool) -> Void
    @Environment(\.colors) private var c

    var body: some View {
        Pressable(action: { onChanged(!value) }) {
            ZStack(alignment: value ? .trailing : .leading) {
                Capsule().fill(value ? c.select : c.control)
                    .overlay(Capsule().strokeBorder(value ? c.selectEdge ?? .clear : .clear, lineWidth: 1.5))
                Circle()
                    .fill(value ? c.selectInk : (c.isDark ? c.ink : .white))
                    .frame(width: 27, height: 27)
                    .padding(2)
            }
            .frame(width: 51, height: 31)
            .frame(height: 44)
            .animation(.easeOut(duration: 0.16), value: value)
        }
        .accessibilityLabel(label ?? "")
        .accessibilityValue(value ? "Activado" : "Desactivado")
        .accessibilityAddTraits(.isToggle)
    }
}

/// Big number with a small unit next to it ("60 kg").
struct NumberWithUnit: View {
    let value: String
    var unit: String?
    var size: CGFloat = 40
    var unitSize: CGFloat = 15
    var color: Color?
    @Environment(\.colors) private var c

    var body: some View {
        var text = Text(value).font(size >= 32 ? .number(size) : .text(size, .semibold).monospacedDigit()).foregroundColor(color ?? c.ink)
        if let unit {
            text = text + Text(" \(unit)").font(.text(unitSize, .medium)).foregroundColor(c.ink2)
        }
        return text.lineLimit(1)
    }
}

/// − value + control for weights. Shows the weight in the unit being used
/// (kg or lb) and, under it, the same weight in the other one; tapping that
/// line swaps the units. The value is always kg.
struct WeightStepper: View {
    /// Nil means body weight; the buttons then add load.
    let valueKg: Double?
    var large = true
    /// Smaller still, to sit next to another stepper in a row.
    var compact = false
    let onChanged: (Double?) -> Void
    @Environment(\.colors) private var c
    @AppStorage(WeightUnit.storageKey) private var unit: WeightUnit = .kg

    /// The API takes up to 500 kg.
    private static let maxKg = 500.0

    var body: some View {
        let box: CGFloat = large ? 72 : 44
        // Both lines keep 44 targets: they reach past the row's height, not
        // past each other.
        let overflow: CGFloat = large ? 0 : (compact ? 20 : 16)
        HStack(spacing: 0) {
            stepButton(.minus, "Bajar peso", box: box, action: valueKg.map { v in
                { onChanged(stepped(v, by: -unit.step)) }
            })
            if large { Spacer(minLength: 0) }
            VStack(spacing: 0) {
                // Tapping the number types an exact weight (22,75 kg), which
                // the steps cannot reach.
                Pressable(action: typeWeight, label: "Escribir el peso") {
                    Group {
                        if let value = valueKg {
                            NumberWithUnit(value: unit.format(kg: value), unit: unit.rawValue,
                                           size: large ? 72 : 17, unitSize: large ? 20 : 15)
                        } else {
                            Text("Corporal").font(.text(large ? 34 : 17, .semibold)).foregroundStyle(c.ink)
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.bottom, large ? 0 : 2)
                    .frame(maxWidth: large ? nil : .infinity, minHeight: 44, alignment: large ? .center : .bottom)
                }
                .padding(.top, -overflow)
                // The same weight in the other unit; tap to type in that one.
                Pressable(action: { tick(); unit = unit.other },
                          label: "Cambiar a \(unit.other == .kg ? "kilos" : "libras")") {
                    Text(valueKg.map { "\(unit.other.format(kg: $0)) \(unit.other.rawValue)" }
                         ?? "en \(unit.rawValue) · \(unit.other.rawValue)")
                        .font(.text(large ? 15 : (compact ? 12 : 13), .medium))
                        .foregroundStyle(c.ink2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: large ? nil : .infinity, minHeight: 44, alignment: large ? .center : .top)
                }
                .padding(.bottom, -overflow)
            }
            .frame(width: large ? nil : (compact ? 84 : 108))
            if large { Spacer(minLength: 0) }
            stepButton(.plus, "Subir peso", box: box, action: plusAction)
        }
    }

    private var plusAction: (() -> Void)? {
        let next = stepped(valueKg ?? 0, by: unit.step)
        guard let next, next <= Self.maxKg else { return nil }
        return { onChanged(next) }
    }

    /// One step in the unit on screen. Nil at or below zero (body weight).
    private func stepped(_ kg: Double, by delta: Double) -> Double? {
        // Round to what is shown first, so 20,41 kg reads as 45 lb and +5
        // gives exactly 50 lb, not 49,99.
        let shown = (unit.fromKg(kg) * 100).rounded() / 100
        let next = (unit == .kg ? shown : (shown * 10).rounded() / 10) + delta
        return next <= 0 ? nil : unit.toKg(next)
    }

    private func typeWeight() {
        Task {
            if let entry = await askWeight(initial: valueKg, maxKg: Self.maxKg) { onChanged(entry.kg) }
        }
    }

    private func stepButton(_ icon: AppIconKind, _ label: String, box: CGFloat,
                            action: (() -> Void)?) -> some View {
        Pressable(action: action, label: label) {
            AppIcon(icon, size: large ? 28 : 20, color: c.ink)
                .frame(width: box, height: box)
                .background(c.fill, in: Circle())
                .opacity(action == nil ? 0.4 : 1)
        }
    }
}

/// − value + for whole numbers, such as correcting the reps of a set.
struct CountStepper: View {
    let value: Int
    var min = 0
    var max = 999
    /// For screen readers: "Quitar una de repeticiones".
    var label = "repeticiones"
    /// Smaller, to sit next to another stepper in a row.
    var compact = false
    let onChanged: (Int) -> Void
    @Environment(\.colors) private var c

    var body: some View {
        let row = HStack(spacing: 0) {
            button(.minus, "Quitar una de \(label)", value > min ? { onChanged(value - 1) } : nil)
            Pressable(action: typeValue, label: "Escribir \(label)") {
                Text("\(value)")
                    .font(compact ? .text(17, .semibold).monospacedDigit() : .number(44))
                    .foregroundStyle(c.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(width: compact ? 48 : 72, height: compact ? 44 : 56)
            }
            button(.plus, "Sumar una de \(label)", value < max ? { onChanged(value + 1) } : nil)
        }
        if compact {
            row.background(c.fill, in: RoundedRectangle(cornerRadius: 14))
        } else {
            row
        }
    }

    private func typeValue() {
        Task {
            if let n = await askCount(title: label.prefix(1).uppercased() + label.dropFirst(),
                                      initial: value, min: min, max: max) {
                onChanged(n)
            }
        }
    }

    private func button(_ icon: AppIconKind, _ semantic: String, _ action: (() -> Void)?) -> some View {
        Pressable(action: action, label: semantic) {
            AppIcon(icon, size: compact ? 20 : 24, color: c.ink)
                .frame(width: compact ? 44 : 56, height: compact ? 44 : 56)
                .background(compact ? .clear : c.fill, in: Circle())
                .opacity(action == nil ? 0.4 : 1)
        }
    }
}

/// A labelled stat used in the rest screen, summary and progress.
struct StatCell<Value: View>: View {
    let label: String
    @ViewBuilder let value: Value
    var footnote: String?
    var footnoteColor: Color?
    @Environment(\.colors) private var c

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AppLabel(label)
            value
            if let footnote {
                Text(footnote)
                    .font(.text(13, footnoteColor != nil ? .semibold : .regular))
                    .foregroundStyle(footnoteColor ?? c.ink2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Two stats side by side, each on its own tile.
struct StatPair<Left: View, Right: View>: View {
    @ViewBuilder let left: Left
    @ViewBuilder let right: Right
    @Environment(\.colors) private var c

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            tile(left)
            tile(right)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func tile(_ content: some View) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .card(tile: true)
    }
}

/// Thin progress track (calibration, rest timer).
struct ProgressTrack: View {
    let value: Double
    var height: CGFloat = 6
    var fill: Color?
    @Environment(\.colors) private var c

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(c.fill)
                Capsule()
                    .fill(fill ?? c.ink)
                    .frame(width: geo.size.width * min(1, max(0, value)))
            }
        }
        .frame(height: height)
    }
}

/// A hairline.
struct Rule: View {
    @Environment(\.colors) private var c

    var body: some View {
        Rectangle().fill(c.line).frame(height: 0.5)
    }
}

/// Bottom border helper used by list rows.
extension View {
    func bottomRule(_ color: Color, visible: Bool = true) -> some View {
        overlay(alignment: .bottom) {
            if visible { Rectangle().fill(color).frame(height: 0.5) }
        }
    }

    func topRule(_ color: Color, visible: Bool = true) -> some View {
        overlay(alignment: .top) {
            if visible { Rectangle().fill(color).frame(height: 0.5) }
        }
    }

    /// Every screen: theme background edge to edge, no navigation bar.
    func screen() -> some View {
        modifier(ScreenModifier())
    }
}

private struct ScreenModifier: ViewModifier {
    @Environment(\.colors) private var c

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(c.bg.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
    }
}

/// Wraps chips onto several lines (Flutter's Wrap).
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var runSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + runSpacing
                rowHeight = 0
            }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: proposal.width ?? maxX, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + runSpacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Titles, cards and lists

/// Never proposes or takes more than `height`, but hugs shorter content.
struct HeightCap: Layout {
    let height: CGFloat

    private func capped(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: proposal.width, height: min(proposal.height ?? height, height))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(capped(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// The main action of a screen with scroll, always in view at the bottom.
struct BottomAction<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.colors) private var c

    var body: some View {
        content
            .padding(EdgeInsets(top: 12, leading: kGutter, bottom: 12, trailing: kGutter))
            .background(c.bg.opacity(0.94).ignoresSafeArea(edges: .bottom))
    }
}

/// Bold title; it drops to 28 (or wraps) when it does not fit on one line. No
/// horizontal padding.
struct ScreenTitle: View {
    let title: String
    let subtitle: String?
    let size: CGFloat
    @Environment(\.colors) private var c

    init(_ title: String, subtitle: String? = nil, size: CGFloat = 34) {
        self.title = title
        self.subtitle = subtitle
        self.size = size
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                Text(title).font(.text(size, .bold)).tracking(-0.4).lineLimit(1)
                Text(title).font(.text(min(size, 28), .bold)).tracking(-0.3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(c.ink)
            .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(.text(15))
                    .foregroundStyle(c.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Title of a group, aligned with the text inside the cards.
struct SectionTitle: View {
    let text: String
    @Environment(\.colors) private var c

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.text(15, .semibold))
            .foregroundStyle(c.ink2)
            .padding(.leading, c.container == .plain ? 0 : 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Title of a bottom sheet.
struct SheetTitle: View {
    let title: String
    let subtitle: String?
    @Environment(\.colors) private var c

    init(_ title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.text(22, .semibold))
                .tracking(-0.2)
                .foregroundStyle(c.ink)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle).font(.text(13)).foregroundStyle(c.ink2)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// Padding on a container. A `tile` sits next to others, so it never grows
    /// past its own width.
    func card(_ padding: CGFloat = 16, tile: Bool = false) -> some View {
        modifier(CardModifier(padding: padding, tile: tile))
    }

    /// The container of the theme around content that already has its own
    /// padding: filled, outlined, or just hairlines. Without a box the content
    /// moves `bleed` out, so it lines up with the screen's margin.
    func container(bleed: CGFloat = 16, inSheet: Bool = false, clipped: Bool = false) -> some View {
        modifier(ContainerModifier(bleed: bleed, inSheet: inSheet, clipped: clipped))
    }

    /// One row of a container drawn row by row (lazy and reorderable lists).
    func containerSlice(first: Bool, last: Bool, dividerInset: CGFloat) -> some View {
        modifier(ContainerSlice(first: first, last: last, dividerInset: dividerInset))
    }
}

private struct CardModifier: ViewModifier {
    let padding: CGFloat
    let tile: Bool
    @Environment(\.colors) private var c

    func body(content: Content) -> some View {
        if tile && c.container == .plain {
            content
                .padding(.vertical, padding)
                .padding(.trailing, padding)
                .overlay(alignment: .top) { Rectangle().fill(c.line).frame(height: 0.5) }
        } else {
            content.padding(padding).container(bleed: padding)
        }
    }
}

private struct ContainerModifier: ViewModifier {
    let bleed: CGFloat
    let inSheet: Bool
    let clipped: Bool
    @Environment(\.colors) private var c

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: kRadius)
        switch c.container {
        case .filled:
            content
                .background(inSheet ? c.sheetCard : c.surface, in: shape)
                .modifier(ClipCard(on: clipped))
        case .outlined:
            content
                .background(inSheet ? c.sheetCard : c.surface, in: shape)
                .modifier(ClipCard(on: clipped))
                .overlay(shape.strokeBorder(c.outline ?? c.line, lineWidth: 1).allowsHitTesting(false))
        case .plain:
            content
                // Only on top: two containers in a row share one line.
                .overlay(alignment: .top) { rule }
                .padding(.horizontal, -bleed)
        }
    }

    private var rule: some View {
        Rectangle().fill(c.line).frame(height: 0.5).padding(.horizontal, bleed).allowsHitTesting(false)
    }
}

/// Clips only when asked: a clip also cuts touch areas that stick out.
private struct ClipCard: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        if on { content.clipShape(RoundedRectangle(cornerRadius: kRadius)) } else { content }
    }
}

private struct ContainerSlice: ViewModifier {
    let first: Bool
    let last: Bool
    let dividerInset: CGFloat
    @Environment(\.colors) private var c

    func body(content: Content) -> some View {
        let plain = c.container == .plain
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: first ? kRadius : 0, bottomLeadingRadius: last ? kRadius : 0,
            bottomTrailingRadius: last ? kRadius : 0, topTrailingRadius: first ? kRadius : 0)
        content
            .background(plain ? Color.clear : c.surface)
            .overlay(alignment: .top) {
                if plain && first { Rectangle().fill(c.line).frame(height: 0.5).padding(.horizontal, 16) }
            }
            .overlay(alignment: .bottom) {
                if !last {
                    Rectangle().fill(c.line).frame(height: 0.5)
                        .padding(.leading, dividerInset)
                        .padding(.trailing, plain ? 16 : 0)
                }
            }
            .clipShape(plain ? AnyShape(Rectangle()) : AnyShape(shape))
            .overlay {
                if c.container == .outlined {
                    // The whole box, of which only this row's part shows.
                    RoundedRectangle(cornerRadius: kRadius)
                        .strokeBorder(c.outline ?? c.line, lineWidth: 1)
                        .padding(.top, first ? 0 : -kRadius * 2)
                        .padding(.bottom, last ? 0 : -kRadius * 2)
                        .allowsHitTesting(false)
                }
            }
            .clipped()
            .padding(.horizontal, plain ? kGutter - 16 : kGutter)
    }
}

/// Inset list: rows stacked on one container.
struct ListCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity)
            .container(clipped: true)
    }
}

/// Row of a `ListCard`. Without an action it is plain content, not a button.
struct ListRow<Trailing: View>: View {
    let title: String
    let subtitle: String?
    let icon: AppIconKind?
    let semibold: Bool
    let chevron: Bool
    let titleColor: Color?
    let action: (() -> Void)?
    let trailing: Trailing
    @Environment(\.colors) private var c

    init(_ title: String, subtitle: String? = nil, icon: AppIconKind? = nil, semibold: Bool = false,
         chevron: Bool = false, titleColor: Color? = nil, action: (() -> Void)? = nil,
         @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.semibold = semibold
        self.chevron = chevron
        self.titleColor = titleColor
        self.action = action
        self.trailing = trailing()
    }

    var body: some View {
        if let action {
            Pressable(action: action) { row }
        } else {
            row
        }
    }

    private var row: some View {
        HStack(spacing: 12) {
            if let icon { AppIcon(icon, color: titleColor ?? c.ink) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.text(17, semibold ? .semibold : .regular))
                    .foregroundStyle(titleColor ?? c.ink)
                if let subtitle {
                    Text(subtitle).font(.text(13)).foregroundStyle(c.ink2)
                }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
            if chevron { AppIcon(.forward, size: 16, color: c.ink3, strokeWidth: 3) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(minHeight: subtitle == nil ? 52 : 68)
    }
}

extension ListRow where Trailing == EmptyView {
    init(_ title: String, subtitle: String? = nil, icon: AppIconKind? = nil, semibold: Bool = false,
         chevron: Bool = false, titleColor: Color? = nil, action: (() -> Void)? = nil) {
        self.init(title, subtitle: subtitle, icon: icon, semibold: semibold, chevron: chevron,
                  titleColor: titleColor, action: action, trailing: { EmptyView() })
    }
}

/// Hairline between rows; inset 52 when the rows have an icon.
struct RowDivider: View {
    var inset: CGFloat
    @Environment(\.colors) private var c

    init(inset: CGFloat = 16) { self.inset = inset }

    var body: some View {
        Rectangle().fill(c.line).frame(height: 0.5)
            .padding(.leading, inset)
            .padding(.trailing, c.container == .plain ? 16 : 0)
    }
}

/// 44 circle with a 20 icon.
struct RoundButton: View {
    let icon: AppIconKind
    let label: String
    let color: Color?
    private let discColor: Color?
    let action: (() -> Void)?
    @Environment(\.colors) private var c

    init(_ icon: AppIconKind, label: String, color: Color? = nil, background: Color? = nil,
         action: (() -> Void)?) {
        self.icon = icon
        self.label = label
        self.color = color
        discColor = background
        self.action = action
    }

    var body: some View {
        Pressable(action: action, label: label) {
            AppIcon(icon, size: 20, color: color ?? c.ink)
                .frame(width: 44, height: 44)
                .background(discColor ?? c.fill, in: Circle())
                .opacity(action == nil ? 0.4 : 1)
        }
    }
}

/// Short notice inside a screen.
struct NoteBox: View {
    enum Kind { case neutral, sensor, warning, error }

    let text: String
    let kind: Kind
    let icon: AppIconKind?
    @Environment(\.colors) private var c

    init(_ text: String, kind: Kind = .neutral, icon: AppIconKind? = nil) {
        self.text = text
        self.kind = kind
        self.icon = icon
    }

    var body: some View {
        let fg = foreground
        HStack(alignment: .top, spacing: 12) {
            if let icon { AppIcon(icon, size: 20, color: fg) }
            Text(text)
                .font(.text(13, kind == .neutral ? .regular : .medium))
                .foregroundStyle(fg)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(tint, in: RoundedRectangle(cornerRadius: kRadius))
    }

    private var foreground: Color {
        switch kind {
        case .neutral: c.ink2
        case .sensor: c.sensor
        case .warning: c.amber
        case .error: c.red
        }
    }

    private var tint: Color {
        switch kind {
        case .neutral: c.fill
        case .sensor: c.sensorTint
        case .warning: c.amberTint
        case .error: c.redTint
        }
    }
}

/// Letter of an exercise in a biserie: A filled, the others outlined.
struct LetterBadge: View {
    let letter: String
    @Environment(\.colors) private var c

    init(_ letter: String) { self.letter = letter }

    var body: some View {
        let filled = letter == "A"
        Text(letter)
            .font(.text(13, .bold))
            .foregroundStyle(filled ? c.bg : c.ink)
            .frame(width: 24, height: 24)
            .background(filled ? c.ink : c.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(c.ink, lineWidth: 1.5))
            .accessibilityLabel("Ejercicio \(letter)")
    }
}

/// Stat on a surface tile.
struct StatTile: View {
    let label: String
    let value: String
    let unit: String?
    let footnote: String?
    let footnoteColor: Color?
    @Environment(\.colors) private var c

    init(label: String, value: String, unit: String? = nil, footnote: String? = nil, footnoteColor: Color? = nil) {
        self.label = label
        self.value = value
        self.unit = unit
        self.footnote = footnote
        self.footnoteColor = footnoteColor
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AppLabel(label)
            NumberWithUnit(value: value, unit: unit, size: 32)
                .minimumScaleFactor(0.6)
            if let footnote {
                Text(footnote)
                    .font(.text(13, footnoteColor != nil ? .semibold : .regular))
                    .foregroundStyle(footnoteColor ?? c.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
        .card(tile: true)
        .accessibilityElement(children: .combine)
    }
}
