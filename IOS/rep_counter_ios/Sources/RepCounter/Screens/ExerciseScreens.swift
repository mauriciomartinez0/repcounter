import SwiftUI

/// "Ejercicios" tab: explore the catalog and open an exercise.
struct CatalogTab: View {
    var body: some View {
        VStack(spacing: 0) {
            TabHeader(title: "Ejercicios")
            ExerciseBrowser { Router.shared.push(.exerciseDetail($0)) }
                .environment(\.browserBottomInset, kTabBarInset)
        }
    }
}

/// Space the catalog leaves under its last row: the floating tab bar's, when
/// there is one.
private struct BrowserBottomInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 24
}

private extension EnvironmentValues {
    var browserBottomInset: CGFloat {
        get { self[BrowserBottomInsetKey.self] }
        set { self[BrowserBottomInsetKey.self] = newValue }
    }
}

/// Placement icon with its name underneath ("Equipo").
struct PlacementTag: View {
    let placement: SensorPlacement
    @Environment(\.colors) private var c

    var body: some View {
        VStack(spacing: 2) {
            AppIcon(placement.icon, size: 22, color: c.ink2)
            Text(placement.label)
                .font(.text(12, .medium))
                .foregroundStyle(c.ink2)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(width: 52)
    }
}

/// The exercise's thumbnail, or its equipment icon when there is none (an
/// exercise the server added after this build).
struct ExerciseThumbnail: View {
    let exercise: Exercise
    var size: CGFloat = 44
    @Environment(\.colors) private var c

    var body: some View {
        Group {
            if let image = ExerciseImages.image(for: exercise.id) {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else {
                AppIcon(exercise.equipment.icon, size: size * 0.55, color: c.ink2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(c.fill)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(c.line, lineWidth: 0.5))
        .accessibilityHidden(true)
    }
}

struct ExerciseRow: View {
    let exercise: Exercise
    /// Nil hides the checkbox.
    var checked: Bool?
    var chevron = false
    /// Nil hides the star.
    var favorite: Bool?
    var onFavorite: () -> Void = {}
    let onTap: () -> Void
    @Environment(\.colors) private var c

    var body: some View {
        HStack(spacing: 0) {
            Pressable(action: onTap) {
                HStack(spacing: 0) {
                    ExerciseThumbnail(exercise: exercise)
                    Spacer().frame(width: 14)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(exercise.name)
                            .font(.text(17))
                            .foregroundStyle(c.ink)
                            .lineLimit(1)
                        Text("\(exercise.equipment.label) · \(exercise.placement.label)")
                            .font(.text(13))
                            .foregroundStyle(c.ink2)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let checked {
                        AppCheckbox(checked: checked).padding(.leading, 12)
                    }
                    if chevron {
                        AppIcon(.forward, size: 16, color: c.ink3, strokeWidth: 2).padding(.leading, 8)
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, favorite == nil ? 16 : 0)
                .frame(height: 68)
            }
            .accessibilityAddTraits(checked == true ? .isSelected : [])
            if let favorite {
                Pressable(action: onFavorite,
                          label: favorite ? "Quitar de favoritos" : "Agregar a favoritos") {
                    AppIcon(favorite ? .star : .starOutline, size: 20, color: c.ink2)
                        .frame(width: 44, height: 68)
                }
                .padding(.trailing, 4)
            }
        }
    }
}

/// One row of an inset list, so long lists keep the card look and stay lazy.
private struct CardSlice: ViewModifier {
    let first: Bool
    let last: Bool
    let dividerInset: CGFloat
    @Environment(\.colors) private var c

    func body(content: Content) -> some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: first ? kRadius : 0, bottomLeadingRadius: last ? kRadius : 0,
            bottomTrailingRadius: last ? kRadius : 0, topTrailingRadius: first ? kRadius : 0)
        content
            .background(c.surface)
            .overlay(alignment: .bottom) {
                if !last {
                    Rectangle().fill(c.line).frame(height: 0.5).padding(.leading, dividerInset)
                }
            }
            .clipShape(shape)
            .padding(.horizontal, kGutter)
    }
}

/// Search, quick picks, equipment filter and muscle groups. Used by the
/// Ejercicios tab (open an exercise) and by the picker (check exercises).
struct ExerciseBrowser: View {
    /// When not nil, rows show a checkbox reflecting this set.
    var selected: Set<String>?
    var showFavorites = true
    var initiallyExpanded: MuscleGroup?
    /// Tap on an exercise or a quick-pick chip.
    let onOpen: (Exercise) -> Void

    @Environment(GymRepository.self) private var repo
    @Environment(\.colors) private var c
    @State private var query = ""
    @State private var equipment: Equipment?
    @State private var quick: QuickList? = .recents
    @State private var expanded: Set<MuscleGroup> = []
    @State private var didSetup = false

    @Environment(\.browserBottomInset) private var bottomInset

    private enum QuickList { case recents, favorites }

    init(selected: Set<String>? = nil, showFavorites: Bool = true, initiallyExpanded: MuscleGroup? = nil,
         onOpen: @escaping (Exercise) -> Void) {
        self.selected = selected
        self.showFavorites = showFavorites
        self.initiallyExpanded = initiallyExpanded
        self.onOpen = onOpen
    }

    private static func fold(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: "á", with: "a")
            .replacingOccurrences(of: "é", with: "e")
            .replacingOccurrences(of: "í", with: "i")
            .replacingOccurrences(of: "ó", with: "o")
            .replacingOccurrences(of: "ú", with: "u")
            .replacingOccurrences(of: "ñ", with: "n")
    }

    private static func words(_ s: String) -> [Substring] {
        s.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
    }

    /// Every word typed starts some word of the name, in any order:
    /// "apertura maquina" finds "Aperturas en máquina (pec deck)".
    private static func matches(_ name: String, _ foldedQuery: String) -> Bool {
        let nameWords = words(fold(name))
        return words(foldedQuery).allSatisfy { typed in nameWords.contains { $0.hasPrefix(typed) } }
    }

    private func row(_ e: Exercise, star: Bool = false, first: Bool = false, last: Bool) -> some View {
        ExerciseRow(exercise: e, checked: selected.map { $0.contains(e.id) },
                    chevron: showFavorites && !star,
                    favorite: star && showFavorites ? repo.favoriteIds.contains(e.id) : nil,
                    onFavorite: { repo.toggleFavorite(e.id) }) { onOpen(e) }
            .modifier(CardSlice(first: first, last: last, dividerInset: 70))
    }

    private func rows(_ list: [Exercise], star: Bool = false) -> some View {
        ForEach(list) { e in
            row(e, star: star, first: e.id == list.first?.id, last: e.id == list.last?.id)
        }
    }

    private func section(_ label: String) -> some View {
        SectionTitle(label)
            .padding(EdgeInsets(top: 24, leading: kGutter, bottom: 8, trailing: kGutter))
    }

    private func groupRow(_ group: MuscleGroup, count: Int, open: Bool, first: Bool, last: Bool) -> some View {
        Pressable(action: {
            if expanded.contains(group) { expanded.remove(group) } else { expanded.insert(group) }
        }) {
            HStack(spacing: 10) {
                Text(group.label)
                    .font(.text(17, open ? .semibold : .regular))
                    .foregroundStyle(c.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(count)")
                    .font(.text(17))
                    .monospacedDigit()
                    .foregroundStyle(c.ink2)
                AppIcon(.forward, size: 16, color: c.ink3, strokeWidth: 2)
                    .rotationEffect(.degrees(open ? 90 : 0))
            }
            .padding(.horizontal, 16)
            .frame(height: 52)
        }
        .accessibilityValue(open ? "Abierto" : "Cerrado")
        .modifier(CardSlice(first: first, last: last, dividerInset: 16))
    }

    private func equipmentChip(_ eq: Equipment) -> some View {
        FillChip(label: eq.label, selected: equipment == eq) {
            equipment = equipment == eq ? nil : eq
        }
    }

    private func quickChip(_ label: String, _ list: QuickList, selected on: Bool) -> some View {
        FillChip(label: label, selected: on) {
            equipment = nil
            quick = on ? nil : list
        }
    }

    /// The quick list on screen: only lists with something in them count, and
    /// an equipment filter takes their place.
    private func shownList(recents: [Exercise], favorites: [Exercise]) -> QuickList? {
        guard equipment == nil, let quick else { return nil }
        switch quick {
        case .recents: return !recents.isEmpty ? .recents : favorites.isEmpty ? nil : .favorites
        case .favorites: return !favorites.isEmpty ? .favorites : recents.isEmpty ? nil : .recents
        }
    }

    var body: some View {
        let folded = Self.fold(query.trimmed)
        let filtered = repo.exercises.filter {
            $0.active && (equipment == nil || $0.equipment == equipment)
                && (folded.isEmpty || Self.matches($0.name, folded))
        }
        let recents = repo.recentExercises()
        let favorites = showFavorites ? repo.favoriteExercises : []
        let shown = shownList(recents: recents, favorites: favorites)

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                SearchField(text: $query)
                    .padding(.horizontal, kGutter)
                    .padding(.top, 8)
                if folded.isEmpty {
                    ChipRow {
                        if !recents.isEmpty { quickChip("Recientes", .recents, selected: shown == .recents) }
                        if !favorites.isEmpty { quickChip("Favoritos", .favorites, selected: shown == .favorites) }
                        ForEach(Equipment.allCases, id: \.self) { equipmentChip($0) }
                    }
                    .contentMargins(.bottom, 0, for: .scrollContent)
                    .padding(.vertical, 10)
                    switch shown {
                    case .recents: rows(recents, star: true)
                    case .favorites: rows(favorites, star: true)
                    case nil: EmptyView()
                    }
                    section("Grupo muscular")
                    ForEach(MuscleGroup.allCases, id: \.self) { group in
                        let inGroup = filtered.filter { $0.muscleGroup == group }
                        let open = expanded.contains(group)
                        let lastGroup = group == MuscleGroup.allCases.last
                        groupRow(group, count: inGroup.count, open: open,
                                 first: group == MuscleGroup.allCases.first,
                                 last: lastGroup && (!open || inGroup.isEmpty))
                        if open {
                            ForEach(inGroup) { e in
                                row(e, last: lastGroup && e.id == inGroup.last?.id)
                            }
                        }
                    }
                } else {
                    FlowLayout(spacing: 8, runSpacing: 0) {
                        ForEach(Equipment.allCases, id: \.self) { equipmentChip($0) }
                    }
                    .padding(.horizontal, kGutter)
                    .padding(.top, 10)
                    section("Resultados")
                    if filtered.isEmpty {
                        Text("Ningún ejercicio coincide con “\(query)”.")
                            .font(.text(15))
                            .foregroundStyle(c.ink2)
                            .padding(.horizontal, kGutter + 16)
                    }
                    rows(filtered)
                }
                // Required by the image license.
                Text("Imágenes © Gym visual — gymvisual.com")
                    .font(.text(12, .medium))
                    .foregroundStyle(c.ink3)
                    .frame(maxWidth: .infinity)
                    .padding(EdgeInsets(top: 24, leading: kGutter, bottom: 0, trailing: kGutter))
            }
        }
        .contentMargins(.bottom, bottomInset, for: .scrollContent)
        .scrollDismissesKeyboard(.immediately)
        .onAppear {
            guard !didSetup else { return }
            didSetup = true
            if let initiallyExpanded { expanded.insert(initiallyExpanded) }
        }
    }
}

/// Exercise detail in two tabs: "Preparar" (how the machine is loaded, where
/// the sensor goes and the weight) and "Tutorial" (demo and steps).
/// "Empezar" opens a free workout with this exercise from either tab.
struct ExerciseDetailScreen: View {
    let exercise: Exercise
    /// The exercise and its alternatives in the routine it was opened from.
    var options: [Exercise] = []
    @Environment(GymRepository.self) private var repo
    @Environment(SensorService.self) private var sensor
    @Environment(\.colors) private var c
    /// The alternative picked; nil means `exercise`.
    @State private var pickedId: String?
    @State private var weight: Double?
    @State private var didSetup = false
    @State private var tab = Tab.setup

    enum Tab: CaseIterable {
        case setup, tutorial

        var label: String {
            switch self {
            case .setup: "Preparar"
            case .tutorial: "Tutorial"
            }
        }
    }

    /// The exercise as the repository has it now, so a change of load
    /// (stack or plates) shows up right away.
    private var current: Exercise {
        let picked = options.first { $0.id == pickedId } ?? exercise
        return repo.exercise(picked.id) ?? picked
    }

    private func pick(_ option: Exercise) {
        guard option.id != current.id else { return }
        tick()
        pickedId = option.id
        resetWeight()
    }

    private func resetWeight() {
        weight = repo.lastWeight(current.id) ?? (current.equipment == .bodyweight ? nil : 20)
    }

    /// Names can be long, so the chips scroll sideways.
    private var optionChips: some View {
        ChipRow {
            ForEach(options) { option in
                FillChip(label: option.name, selected: option.id == current.id) { pick(option) }
            }
        }
        .accessibilityLabel("Elige cuál hacer")
        .padding(.top, 8)
    }

    var body: some View {
        let favorite = repo.favoriteIds.contains(current.id)

        VStack(spacing: 0) {
            BackHeader(actions: { EmptyView() }, trailing: {
                RoundButton(favorite ? .star : .starOutline,
                            label: favorite ? "Quitar de favoritos" : "Agregar a favoritos",
                            background: c.surface) {
                    repo.toggleFavorite(current.id)
                }
            })
            VStack(alignment: .leading, spacing: 2) {
                Text(current.name)
                    .font(.text(28, .bold))
                    .foregroundStyle(c.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .accessibilityAddTraits(.isHeader)
                Text("\(current.muscleGroup.label) · \(current.equipment.label)")
                    .font(.text(15))
                    .foregroundStyle(c.ink2)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, kGutter)
            if options.count > 1 { optionChips }
            TabSwitch(tabs: Tab.allCases, selected: tab, label: \.label) { tab = $0 }
                .padding(EdgeInsets(top: 10, leading: kGutter, bottom: 0, trailing: kGutter))
            // Everything on one screen; it only scrolls where it cannot fit.
            Group {
                switch tab {
                case .setup:
                    ViewThatFits(in: .vertical) {
                        setup(.regular)
                        setup(.compact)
                        setup(.tight)
                        ScrollView { setup(.compact) }
                    }
                case .tutorial:
                    ViewThatFits(in: .vertical) {
                        tutorial(demoHeight: 200, textSize: 15)
                        tutorial(demoHeight: 170, textSize: 14)
                        tutorial(demoHeight: 130, textSize: 13)
                        ScrollView { tutorial(demoHeight: 200, textSize: 15) }
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            // A fresh scroll position for each tab and exercise.
            .id("\(current.id) \(tab.label)")
            PrimaryButton("Empezar", height: 56, fontSize: 17) {
                startWorkout(WorkoutSpec(kind: .free(current, weightKg: weight)), sensor: sensor)
            }
            .padding(EdgeInsets(top: 8, leading: kGutter, bottom: 12, trailing: kGutter))
        }
        .onAppear {
            guard !didSetup else { return }
            didSetup = true
            resetWeight()
        }
    }

    /// How tightly "Preparar" is packed; the first that fits is used.
    private enum Density { case regular, compact, tight }

    private func setup(_ density: Density) -> some View {
        let regular = density == .regular
        let tight = density == .tight
        return VStack(alignment: .leading, spacing: 0) {
            if let load = current.load {
                MachineLoadPicker(load: load, noteSize: tight ? 12 : 13) { repo.setLoad($0, for: current.id) }
                    .padding(.top, tight ? 6 : 10)
            }
            HStack(spacing: 8) {
                Text("Dónde va el sensor")
                    .font(.text(15, .semibold))
                    .foregroundStyle(c.ink2)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !regular && current.onWeightStack { sideMountAction }
            }
            .padding(.top, regular || !current.onWeightStack ? (regular ? 14 : 8) : 0)
            // Takes the height the rest leaves.
            SensorDiagram(exercise: current)
                .frame(maxWidth: .infinity)
                .frame(minHeight: regular ? 112 : (tight ? 64 : 80), idealHeight: regular ? 112 : (tight ? 64 : 80),
                       maxHeight: 190)
                .padding(.top, regular || !current.onWeightStack ? 6 : 0)
            HStack(alignment: .top, spacing: 10) {
                AppIcon(current.placement.icon, size: 22)
                Text("\(current.placement.label). \(current.placementNote)")
                    .font(.text(tight ? 13 : 15))
                    .foregroundStyle(c.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, tight ? 6 : 10)
            if regular && current.onWeightStack {
                sideMountAction.padding(.leading, 32)
            }
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Peso").font(.text(15, .semibold)).foregroundStyle(c.ink)
                    if repo.lastWeight(current.id) != nil {
                        Text("Última vez").font(.text(13)).foregroundStyle(c.ink2)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                WeightStepper(valueKg: weight, large: false, compact: !regular) { weight = $0 }
            }
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .frame(minHeight: regular ? 64 : 56)
            .background(c.surface, in: RoundedRectangle(cornerRadius: kRadius))
            .padding(.top, regular ? 10 : (tight ? 6 : 8))
        }
        .padding(.horizontal, kGutter)
    }

    private var sideMountAction: some View {
        TextAction(label: "¿No se puede arriba?", colorKey: \.ink, weight: .semibold, size: 15) {
            Task {
                let _: Bool? = await OverlayCenter.shared.sheet { _ in AnyView(StackSideMountNote()) }
            }
        }
    }

    private func tutorial(demoHeight: CGFloat, textSize: CGFloat) -> some View {
        let demo = ExerciseDemoView.available(current)
        return VStack(alignment: .leading, spacing: 0) {
            if demo {
                ExerciseDemoView(exercise: current)
                    .frame(maxWidth: .infinity)
                    .frame(height: demoHeight)
                    .padding(.top, 12)
            }
            if !current.tutorialSteps.isEmpty {
                StepsList(steps: current.tutorialSteps, textSize: textSize)
                    .padding(.top, 8)
            }
            if !demo && current.tutorialSteps.isEmpty {
                NoteBox("Este ejercicio todavía no tiene tutorial.")
                    .padding(.top, 16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, kGutter)
    }
}

/// Stack or plates, for machines that come either way. Changes how the
/// sensor counts, so it says so.
struct MachineLoadPicker: View {
    let load: MachineLoad
    var noteSize: CGFloat = 13
    let onChanged: (MachineLoad) -> Void
    @Environment(\.colors) private var c

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Carga")
                    .font(.text(15, .semibold))
                    .foregroundStyle(c.ink2)
                Spacer(minLength: 0)
                TabSwitch(tabs: MachineLoad.allCases, selected: load, label: \.label) { option in
                    if option != load { onChanged(option) }
                }
                .frame(maxWidth: 240)
            }
            Text("Con pila el sensor sigue la altura de las placas; con discos, el giro del brazo.")
                .font(.text(noteSize))
                .foregroundStyle(c.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The side of the stack as an alternative mount. The counting does not care
/// how the sensor is turned (the board uses the length of the acceleration),
/// only that it moves with the stack: loose, it rattles and adds bumps.
struct StackSideMountNote: View {
    @Environment(\.colors) private var c

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle("Si no se puede arriba")
            Text("Pégalo de costado, en la placa superior o en cualquiera por encima del pasador: las de "
                + "abajo no se mueven. Cuenta igual, sin importar cómo quede girado.")
                .font(.text(17))
                .foregroundStyle(c.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)
            Text("Que quede firme. Si queda torcido o se gira un poco no pasa nada, pero si se suelta y "
                + "golpetea suma movimientos que no hiciste: vuelve a pegarlo.")
                .font(.text(15))
                .foregroundStyle(c.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "Agregar a Empuje": check exercises and return them in the order they
/// were checked. With `single`, the first tap returns that exercise.
struct ExercisePickerScreen: View {
    let request: PickerRequest
    @Environment(GymRepository.self) private var repo
    @Environment(\.colors) private var c
    @State private var order: [String] = []

    private func toggle(_ exercise: Exercise) {
        if request.single {
            Router.shared.finishPicker(request, [exercise])
            return
        }
        if let index = order.firstIndex(of: exercise.id) {
            order.remove(at: index)
        } else {
            order.append(exercise.id)
        }
    }

    var body: some View {
        let n = order.count
        VStack(spacing: 0) {
            ModalHeader(title: request.title)
            ExerciseBrowser(selected: request.single ? nil : Set(order), showFavorites: false,
                            initiallyExpanded: .chest, onOpen: toggle)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !request.single {
                        PrimaryButton(n == 0 ? "Agregar ejercicios"
                                          : "Agregar \(n) \(n == 1 ? "ejercicio" : "ejercicios")",
                                      height: 56, fontSize: 17,
                                      action: n == 0 ? nil : {
                                          Router.shared.finishPicker(request, order.compactMap(repo.exercise))
                                      })
                            .padding(EdgeInsets(top: 12, leading: kGutter, bottom: 12, trailing: kGutter))
                            .background(c.bg.opacity(0.94))
                    }
                }
        }
    }
}

/// Numbered steps ("Cómo hacerlo").
struct StepsList: View {
    let steps: [String]
    var textSize: CGFloat = 15
    @Environment(\.colors) private var c

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text("\(i + 1)")
                        .font(.text(textSize + 2, .semibold))
                        .monospacedDigit()
                        .foregroundStyle(c.ink3)
                        .frame(width: 26, alignment: .leading)
                    Text(step)
                        .font(.text(textSize))
                        .foregroundStyle(c.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, textSize > 14 ? 8 : 4)
                .overlay(alignment: .bottom) {
                    if i != steps.count - 1 { RowDivider(inset: 26) }
                }
            }
        }
    }
}
