import SwiftUI

/// "Ejercicios" tab: explore the catalog and open an exercise.
struct CatalogTab: View {
    var body: some View {
        VStack(spacing: 0) {
            TabHeader(title: "Ejercicios")
            ExerciseBrowser { Router.shared.push(.exerciseDetail($0)) }
        }
    }
}

/// Placement icon with its name underneath ("EQUIPO").
struct PlacementTag: View {
    let placement: SensorPlacement
    @Environment(\.colors) private var c

    var body: some View {
        VStack(spacing: 2) {
            AppIcon(placement.icon, color: c.ink)
            Text(placement.label.uppercased())
                .font(.text(11, .semibold))
                .tracking(11 * 0.06)
                .foregroundStyle(c.ink2)
        }
        .frame(width: 52)
    }
}

/// The exercise's thumbnail, or its equipment icon when there is none (an
/// exercise the server added after this build).
struct ExerciseThumbnail: View {
    let exercise: Exercise
    var size: CGFloat = 48
    @Environment(\.colors) private var c

    var body: some View {
        Group {
            if let image = ExerciseImages.image(for: exercise.id) {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else {
                AppIcon(exercise.equipment.icon, size: size * 0.5, color: c.ink2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(c.surface)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: kRadius))
        .overlay(RoundedRectangle(cornerRadius: kRadius).strokeBorder(c.line, lineWidth: 1))
        .accessibilityHidden(true)
    }
}

struct ExerciseRow: View {
    let exercise: Exercise
    /// Nil hides the checkbox.
    var checked: Bool?
    let onTap: () -> Void
    @Environment(\.colors) private var c

    var body: some View {
        Pressable(action: onTap) {
            HStack(spacing: 0) {
                ExerciseThumbnail(exercise: exercise)
                Spacer().frame(width: 12)
                VStack(alignment: .leading, spacing: 2) {
                    Text(exercise.name)
                        .font(.text(17, .medium))
                        .foregroundStyle(c.ink)
                        .lineLimit(1)
                    Text(exercise.equipment.label)
                        .font(.text(13))
                        .foregroundStyle(c.ink2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer().frame(width: 8)
                PlacementTag(placement: exercise.placement)
                if let checked {
                    Spacer().frame(width: 12)
                    AppCheckbox(checked: checked)
                }
            }
            .frame(height: 72)
            .bottomRule(c.line)
        }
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
    @State private var expanded: Set<MuscleGroup> = []
    @State private var didSetup = false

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

    private func row(_ e: Exercise) -> some View {
        ExerciseRow(exercise: e, checked: selected.map { $0.contains(e.id) }) { onOpen(e) }
            .padding(.horizontal, kGutter)
    }

    private func section(_ label: String) -> some View {
        AppLabel(label)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 24, leading: kGutter, bottom: 8, trailing: kGutter))
    }

    var body: some View {
        let folded = Self.fold(query.trimmed)
        let filtered = repo.exercises.filter {
            $0.active && (equipment == nil || $0.equipment == equipment)
                && (folded.isEmpty || Self.matches($0.name, folded))
        }
        let recents = repo.recentExercises()
        let favorites = repo.favoriteExercises

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                SearchField(text: $query)
                    .padding(.horizontal, kGutter)
                if folded.isEmpty && !recents.isEmpty {
                    section("Recientes")
                    ChipRow {
                        ForEach(recents) { e in
                            OutlineChip(label: e.name, icon: e.equipment.icon) { onOpen(e) }
                        }
                    }
                }
                if folded.isEmpty && showFavorites && !favorites.isEmpty {
                    section("Favoritos")
                    ChipRow {
                        ForEach(favorites) { e in
                            OutlineChip(label: e.name, icon: e.equipment.icon) { onOpen(e) }
                        }
                    }
                }
                section("Equipo")
                ChipRow {
                    ForEach(Equipment.allCases, id: \.self) { eq in
                        FillChip(label: eq.label, selected: equipment == eq, icon: eq.icon, fontSize: 14) {
                            equipment = equipment == eq ? nil : eq
                        }
                    }
                }
                if !folded.isEmpty {
                    section("Resultados")
                    if filtered.isEmpty {
                        Text("Ningún ejercicio coincide con \"\(query)\".")
                            .font(.text(16))
                            .foregroundStyle(c.ink2)
                            .padding(.horizontal, kGutter)
                    }
                    ForEach(filtered) { row($0) }
                } else {
                    section("Grupo muscular")
                    ForEach(MuscleGroup.allCases, id: \.self) { group in
                        let inGroup = filtered.filter { $0.muscleGroup == group }
                        let open = expanded.contains(group)
                        Pressable(action: {
                            if expanded.contains(group) { expanded.remove(group) } else { expanded.insert(group) }
                        }) {
                            HStack {
                                Text(group.label)
                                    .font(.text(19, open ? .semibold : .medium))
                                    .foregroundStyle(c.ink)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text("\(inGroup.count)")
                                    .font(.number(22))
                                    .foregroundStyle(c.ink2)
                            }
                            .frame(height: 56)
                            .bottomRule(open ? c.ink : c.line)
                            .padding(.horizontal, kGutter)
                        }
                        if open {
                            ForEach(inGroup) { row($0) }
                        }
                    }
                }
                // Required by the image license.
                Text("Imágenes © Gym visual — gymvisual.com")
                    .font(.text(12))
                    .foregroundStyle(c.ink3)
                    .padding(EdgeInsets(top: 24, leading: kGutter, bottom: 0, trailing: kGutter))
            }
            .padding(.bottom, 24)
        }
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
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(options) { option in
                    FillChip(label: option.name, selected: option.id == current.id, fontSize: 14) { pick(option) }
                }
            }
            .padding(.horizontal, kGutter)
        }
        .accessibilityLabel("Elige cuál hacer")
        .padding(.top, 10)
    }

    var body: some View {
        let favorite = repo.favoriteIds.contains(current.id)

        VStack(spacing: 0) {
            BackHeader {
                IconTapTarget(icon: favorite ? .star : .starOutline,
                              label: favorite ? "Quitar de favoritos" : "Agregar a favoritos") {
                    repo.toggleFavorite(current.id)
                }
                Spacer().frame(width: 8)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(current.name)
                    .font(.text(26, .medium))
                    .foregroundStyle(c.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                Text("\(current.muscleGroup.label) · \(current.equipment.label)")
                    .font(.text(14))
                    .foregroundStyle(c.ink2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, kGutter)
            if options.count > 1 { optionChips }
            TabSwitch(tabs: Tab.allCases, selected: tab, label: \.label) { tab = $0 }
                .padding(EdgeInsets(top: 4, leading: kGutter, bottom: 0, trailing: kGutter))
            // Everything on one screen; it only scrolls where it cannot fit.
            Group {
                switch tab {
                case .setup:
                    ViewThatFits(in: .vertical) {
                        setup
                        ScrollView { setup }
                    }
                case .tutorial:
                    ViewThatFits(in: .vertical) {
                        tutorial(demoHeight: 210, textSize: 16)
                        tutorial(demoHeight: 170, textSize: 14)
                        tutorial(demoHeight: 130, textSize: 13)
                        ScrollView { tutorial(demoHeight: 170, textSize: 14) }
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            // A fresh scroll position for each tab and exercise.
            .id("\(current.id) \(tab.label)")
            PrimaryButton("Empezar", height: 60) {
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

    private var setup: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let load = current.load {
                MachineLoadPicker(load: load) { repo.setLoad($0, for: current.id) }
                    .padding(.top, 10)
            }
            AppLabel("Dónde va el sensor")
                .padding(.top, 12)
            // Takes the height the rest leaves.
            SensorDiagram(exercise: current)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 84, idealHeight: 84, maxHeight: 200)
                .padding(.top, 6)
            HStack(alignment: .top, spacing: 10) {
                AppIcon(current.placement.icon, size: 22)
                (Text("\(current.placement.label). ").font(.text(15, .semibold)).foregroundColor(c.ink)
                    + Text(current.placementNote).font(.text(15)).foregroundColor(c.ink2))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, 8)
            if current.onWeightStack {
                TextAction(label: "¿No se puede arriba?", size: 14, underline: true) {
                    Task {
                        let _: Bool? = await OverlayCenter.shared.sheet { _ in AnyView(StackSideMountNote()) }
                    }
                }
            }
            HStack(spacing: 8) {
                AppLabel(repo.lastWeight(current.id) == nil ? "Peso" : "Peso · última vez")
                    .frame(maxWidth: .infinity, alignment: .leading)
                WeightStepper(valueKg: weight, large: false) { weight = $0 }
            }
            .frame(height: 64)
            .padding(.top, 4)
        }
        .padding(.horizontal, kGutter)
    }

    private func tutorial(demoHeight: CGFloat, textSize: CGFloat) -> some View {
        let demo = ExerciseDemoView.available(current)
        return VStack(alignment: .leading, spacing: 0) {
            if demo {
                ExerciseDemoView(exercise: current)
                    .frame(maxWidth: .infinity)
                    .frame(height: demoHeight)
                    .padding(.top, 10)
            }
            if !current.tutorialSteps.isEmpty {
                StepsList(steps: current.tutorialSteps, textSize: textSize)
                    .padding(.top, 6)
            }
            if !demo && current.tutorialSteps.isEmpty {
                Text("Este ejercicio todavía no tiene tutorial.")
                    .font(.text(16))
                    .foregroundStyle(c.ink2)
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
    let onChanged: (MachineLoad) -> Void
    @Environment(\.colors) private var c

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                AppLabel("Carga")
                Spacer(minLength: 0)
                ForEach(MachineLoad.allCases, id: \.self) { option in
                    FillChip(label: option.label, selected: option == load, fontSize: 14,
                             action: { if option != load { tick(); onChanged(option) } })
                }
            }
            Text("Con pila el sensor sigue la altura de las placas; con discos, el giro del brazo.")
                .font(.text(12))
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
        VStack(alignment: .leading, spacing: 8) {
            AppLabel("Si no se puede arriba", color: c.ink2)
            Text("Pégalo de costado, en la placa superior o en cualquiera por encima del pasador: las de "
                + "abajo no se mueven. Cuenta igual, sin importar cómo quede girado.")
                .font(.text(16))
                .foregroundStyle(c.ink)
            Text("Que quede firme. Si queda torcido o se gira un poco no pasa nada, pero si se suelta y "
                + "golpetea suma movimientos que no hiciste: vuelve a pegarlo.")
                .font(.text(15))
                .foregroundStyle(c.ink2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(c.surface, in: RoundedRectangle(cornerRadius: kRadius))
    }
}

/// "Agregar a Empuje": check exercises and return them in the order they
/// were checked. With `single`, the first tap returns that exercise.
struct ExercisePickerScreen: View {
    let request: PickerRequest
    @Environment(GymRepository.self) private var repo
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
            Spacer().frame(height: 16)
            ExerciseBrowser(selected: request.single ? nil : Set(order), showFavorites: false,
                            initiallyExpanded: .chest, onOpen: toggle)
            if !request.single {
                PrimaryButton(n == 0 ? "Agregar ejercicios" : "Agregar \(n) \(n == 1 ? "ejercicio" : "ejercicios")",
                              action: n == 0 ? nil : {
                                  Router.shared.finishPicker(request, order.compactMap(repo.exercise))
                              })
                    .padding(EdgeInsets(top: 16, leading: kGutter, bottom: 32, trailing: kGutter))
            }
        }
    }
}

/// Numbered steps ("Cómo hacerlo").
struct StepsList: View {
    let steps: [String]
    var textSize: CGFloat = 16
    @Environment(\.colors) private var c

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                HStack(alignment: .top, spacing: 0) {
                    Text("\(i + 1)")
                        .font(.number(textSize + 3))
                        .foregroundStyle(c.ink3)
                        .frame(width: 24, alignment: .leading)
                    Text(step)
                        .font(.text(textSize))
                        .foregroundStyle(c.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, textSize > 15 ? 7 : 4)
                .bottomRule(c.line, visible: i != steps.count - 1)
            }
        }
    }
}
