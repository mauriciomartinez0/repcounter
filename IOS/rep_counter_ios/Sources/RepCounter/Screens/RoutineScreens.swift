import SwiftUI

func routineSubtitle(_ routine: Routine) -> String {
    let n = routine.items.count
    return "\(n) \(plural(n, "ejercicio", "ejercicios")) · \(routine.estimatedMinutes) min"
}

/// "4 × 8 · 60 kg · descanso 2:00".
func routineItemLine(_ item: RoutineItem, letter: String? = nil) -> String {
    "\(item.sets) × \(item.reps) · "
        + (item.weightKg == nil ? "peso corporal" : "\(formatKg(item.weightKg!)) kg")
        + routineRestText(item, letter: letter)
}

/// " · descanso 2:00". In a pair ("biserie") the rest comes after the round,
/// so only B shows it.
func routineRestText(_ item: RoutineItem, letter: String?) -> String {
    let rest = " · descanso \(formatClock(item.restSeconds))"
    switch letter {
    case nil: return rest
    case "B": return rest + " por ronda"
    default: return ""
    }
}

/// Where an item sits in its routine: 1, 2A, 2B, 3...
struct RoutinePosition {
    let number: Int
    /// "A" or "B" in a pair, nil otherwise.
    let letter: String?
}

func routinePositions(_ items: [RoutineItem]) -> [RoutinePosition] {
    var number = 0
    return items.indices.map { i in
        let partner = items.partner(of: i)
        if let partner, partner < i { return RoutinePosition(number: number, letter: "B") }
        number += 1
        return RoutinePosition(number: number, letter: partner == nil ? nil : "A")
    }
}

/// How a plan is drawn: normal exercises that follow each other share a
/// card, a pair ("biserie") has its own.
struct RoutineSection: Identifiable {
    var indices: [Int]
    let isPair: Bool

    var id: Int { indices.first ?? -1 }
}

func routineSections(_ items: [RoutineItem]) -> [RoutineSection] {
    var sections: [RoutineSection] = []
    for i in items.indices {
        if let partner = items.partner(of: i) {
            if partner > i { sections.append(RoutineSection(indices: [i, partner], isPair: true)) }
        } else if let last = sections.last, !last.isPair {
            sections[sections.count - 1].indices.append(i)
        } else {
            sections.append(RoutineSection(indices: [i], isPair: false))
        }
    }
    return sections
}

/// "Biserie · 3 rondas".
func pairTitle(_ a: RoutineItem, _ b: RoutineItem) -> String {
    let rounds = min(a.sets, b.sets)
    return "Biserie · \(rounds) \(plural(rounds, "ronda", "rondas"))"
}

/// The cards of a plan. `row` draws the item at an index.
struct RoutinePlan<Row: View>: View {
    let items: [RoutineItem]
    /// Where the line between two rows of a card starts.
    var dividerInset: CGFloat = 52
    @ViewBuilder let row: (Int) -> Row

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(routineSections(items)) { section in
                VStack(alignment: .leading, spacing: 8) {
                    if section.isPair {
                        SectionTitle(pairTitle(items[section.indices[0]], items[section.indices[1]]))
                    }
                    ListCard {
                        ForEach(section.indices, id: \.self) { i in
                            if i != section.indices.first && !section.isPair {
                                RowDivider(inset: dividerInset)
                            }
                            row(i)
                        }
                    }
                }
            }
        }
    }
}

/// One exercise of a plan: its number or letter, name, plan, alternatives
/// and where the sensor goes.
struct RoutinePlanRow: View {
    let position: RoutinePosition
    var showsNumber = true
    let name: String
    let line: String
    let alternatives: [String]
    var placement: SensorPlacement?
    @Environment(\.colors) private var c

    var body: some View {
        HStack(spacing: 12) {
            if let letter = position.letter {
                PairRail(letter: letter)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Biserie \(position.number), \(letter)")
            } else if showsNumber {
                Text("\(position.number)")
                    .font(.number(32))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .foregroundStyle(c.ink3)
                    .frame(width: 24, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.text(17, .semibold))
                    .foregroundStyle(c.ink)
                    .lineLimit(1)
                Text(line)
                    .font(.text(13))
                    .foregroundStyle(c.ink2)
                    .lineLimit(2)
                ForEach(Array(alternatives.enumerated()), id: \.offset) { _, alternative in
                    AlternativeLine(name: alternative, size: 13)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
            if let placement { PlacementPill(placement: placement) }
        }
        .padding(.horizontal, 16)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The badge of a pair, centered, with the line that reaches the other one.
private struct PairRail: View {
    let letter: String
    @Environment(\.colors) private var c

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(letter == "B" ? c.control : .clear).frame(width: 2)
            LetterBadge(letter)
            Rectangle().fill(letter == "A" ? c.control : .clear).frame(width: 2)
        }
        .frame(width: 24)
        .frame(maxHeight: .infinity)
    }
}

private struct PlacementPill: View {
    let placement: SensorPlacement
    @Environment(\.colors) private var c

    var body: some View {
        Text(placement.label)
            .font(.text(12, .medium))
            .foregroundStyle(c.ink2)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(c.fill, in: Capsule())
    }
}

struct RoutinesTab: View {
    @Environment(GymRepository.self) private var repo
    @Environment(TrainerController.self) private var trainer
    @Environment(\.colors) private var c
    /// "Ordenar": the list turns into one to move routines up and down.
    @State private var ordering = false

    var body: some View {
        VStack(spacing: 0) {
            TabHeader(title: "Rutinas") {
                if ordering {
                    TextAction(label: "Listo", colorKey: \.ink, weight: .semibold, size: 17) { ordering = false }
                } else if repo.routines.count > 1 {
                    TextAction(label: "Ordenar", weight: .semibold, size: 15) { ordering = true }
                        .accessibilityLabel("Ordenar las rutinas")
                }
            }
            if ordering {
                RoutineOrderList()
            } else {
                list
            }
        }
        .onChange(of: repo.routines.count) { _, n in
            if n < 2 { ordering = false }
        }
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if repo.routines.isEmpty && repo.lastSyncedAt == nil && repo.syncStatus != .idle {
                    Group {
                        if repo.syncStatus == .syncing {
                            NoteBox("Cargando tus rutinas…")
                        } else {
                            NoteBox("No se pudieron cargar tus rutinas. Revisa tu internet; se reintenta solo.",
                                    kind: .warning, icon: .warning)
                        }
                    }
                    .padding(.bottom, 16)
                }
                ListCard {
                    ForEach(repo.routines) { routine in
                        ListRow(routine.name, subtitle: routineSubtitle(routine), semibold: true, chevron: true,
                                action: { Router.shared.push(.routineDetail(routine.id, client: repo.client)) }) {
                            if let owner = routineOwnerTag(routine, in: repo, trainer: trainer) { TagPill(owner) }
                        }
                        RowDivider()
                    }
                    ListRow("Nueva rutina", icon: .plus, action: {
                        Router.shared.push(.routineEditor(nil, client: repo.client))
                    })
                }
                SectionTitle("Más formas de entrenar")
                    .padding(.top, 32)
                    .padding(.bottom, 8)
                ListCard {
                    ListRow("Biblioteca de rutinas", subtitle: "Programas conocidos para copiar.", icon: .book,
                            chevron: true, action: { Router.shared.push(.routineLibrary(client: repo.client)) })
                        .accessibilityLabel("Biblioteca de rutinas: programas para copiar")
                    RowDivider(inset: 52)
                    ListRow("Entrenamiento libre", subtitle: "Sin rutina. Eliges sobre la marcha.",
                            icon: .dumbbell, chevron: true, action: startFreeWorkout)
                }
            }
            .padding(EdgeInsets(top: 12, leading: kGutter, bottom: 16, trailing: kGutter))
        }
        .contentMargins(.bottom, kTabBarInset, for: .scrollContent)
    }
}

extension RoutinesTab {
    /// For the user, the Ejercicios tab, where any exercise starts one. For a
    /// trainer's client the exercise is picked here instead and opened with
    /// that client, so the workout is recorded in the client's account.
    fileprivate func startFreeWorkout() {
        guard let client = repo.client else {
            Router.shared.homeTab = .exercises
            return
        }
        Router.shared.pickExercises(title: "Entrenamiento libre", single: true) { picked in
            guard let exercise = picked.first else { return }
            Router.shared.push(.exerciseDetail(exercise, client: client))
        }
    }
}

/// The routines, to put in order: drag a row by its handle, or use the
/// arrows. Every move is saved right away; "Listo" only closes.
private struct RoutineOrderList: View {
    @Environment(GymRepository.self) private var repo
    @Environment(\.colors) private var c

    private func move(from: IndexSet, to: Int) {
        var ids = repo.routines.map(\.id)
        ids.move(fromOffsets: from, toOffset: to)
        repo.reorderRoutines(ids)
    }

    private func step(_ index: Int, by delta: Int) {
        let target = index + delta
        guard repo.routines.indices.contains(target) else { return }
        var ids = repo.routines.map(\.id)
        ids.swapAt(index, target)
        withAnimation(.easeOut(duration: 0.2)) { repo.reorderRoutines(ids) }
        tick()
    }

    var body: some View {
        let routines = repo.routines
        List {
            NoteBox("Arrastra desde el asa o usa las flechas. La primera queda arriba.")
                .padding(EdgeInsets(top: 4, leading: kGutter, bottom: 16, trailing: kGutter))
                .clearListRow()
            ForEach(Array(routines.enumerated()), id: \.element.id) { i, routine in
                let last = i == routines.count - 1
                HStack(spacing: 8) {
                    AppIcon(.dragHandle, color: c.ink3)
                        .frame(width: 44, height: 76)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(routine.name)
                            .font(.text(17, .semibold))
                            .foregroundStyle(c.ink)
                            .lineLimit(1)
                        Text(routineSubtitle(routine))
                            .font(.text(13))
                            .foregroundStyle(c.ink2)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    arrow(.arrowUp, "Subir \(routine.name)", i > 0 ? { step(i, by: -1) } : nil)
                    arrow(.arrowDown, "Bajar \(routine.name)", last ? nil : { step(i, by: 1) })
                }
                .padding(.leading, 4)
                .padding(.trailing, 12)
                .frame(height: 76)
                .containerSlice(first: i == 0, last: last, dividerInset: 16)
                .clearListRow()
            }
            .onMove(perform: move)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .contentMargins(.bottom, kTabBarInset, for: .scrollContent)
    }

    private func arrow(_ icon: AppIconKind, _ label: String, _ action: (() -> Void)?) -> some View {
        Pressable(action: action, label: label) {
            AppIcon(icon, size: 20, color: c.ink)
                .frame(width: 44, height: 44)
                .background(c.fill, in: Circle())
                .opacity(action == nil ? 0.4 : 1)
        }
    }
}

private extension View {
    /// A list row that only shows what it draws: no inset, separator or
    /// background of its own.
    func clearListRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

struct RoutineDetailScreen: View {
    let routineId: String
    @Environment(GymRepository.self) private var repo
    @Environment(TrainerController.self) private var trainer
    @Environment(CatalogStore.self) private var catalog
    @Environment(SensorService.self) private var sensor
    @Environment(WorkoutCenter.self) private var workouts
    @Environment(\.colors) private var c

    var body: some View {
        if let routine = repo.routine(routineId) {
            let items = routine.items
            let positions = routinePositions(items)
            VStack(spacing: 0) {
                BackHeader()
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        ScreenTitle(routine.name, subtitle: routineSubtitle(routine))
                        let manageable = trainer.canManage(routine, in: repo)
                        if let owner = routineOwnerNote(routine, in: repo, trainer: trainer) {
                            NoteBox(owner, icon: manageable ? nil : .people)
                        }
                        HStack(spacing: 8) {
                            // Routines managed by someone else (a trainer, or
                            // the client for a trainer) are read-only.
                            if manageable {
                                SecondaryButton("Editar", height: 44, fontSize: 15) {
                                    Router.shared.push(.routineEditor(routine, client: repo.client))
                                }
                            }
                            SecondaryButton("Duplicar", height: 44, fontSize: 15) {
                                let copy = repo.duplicateRoutine(routine.id)
                                Router.shared.replaceTop(with: .routineDetail(copy.id, client: repo.client))
                                showMessage("Rutina duplicada.")
                            }
                            SecondaryButton("Progreso", height: 44, fontSize: 15) {
                                Router.shared.push(.routineProgress(routine.id, client: repo.client))
                            }
                        }
                        SecondaryButton("Copiar como texto", height: 44, fontSize: 15, action: items.isEmpty ? nil : {
                            UIPasteboard.general.string = routineExportText(routine) { id in
                                catalog.exercise(id)?.name ?? "Ejercicio no disponible"
                            }
                            showMessage("Rutina copiada. Pégala donde quieras.")
                        })
                        if items.isEmpty {
                            NoteBox("Esta rutina no tiene ejercicios. Agrégalos desde Editar.")
                        }
                        RoutinePlan(items: items) { i in
                            row(items[i], position: positions[i])
                        }
                    }
                    .padding(EdgeInsets(top: 8, leading: kGutter, bottom: 24, trailing: kGutter))
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    BottomAction {
                        PrimaryButton("Empezar entrenamiento", action: items.isEmpty ? nil : {
                            startRoutine(routine, repo: repo, sensor: sensor, workouts: workouts)
                        })
                    }
                }
            }
        } else {
            // Deleted from the editor.
            Color.clear
        }
    }

    private func row(_ item: RoutineItem, position: RoutinePosition) -> some View {
        let exercise = catalog.exercise(item.exerciseId)
        let alternatives = item.alternativeIds.compactMap(catalog.exercise)
        return Pressable(action: exercise.map { e in {
            Router.shared.push(.exerciseDetail(e, options: alternatives.isEmpty ? [] : [e] + alternatives,
                                               client: repo.client))
        } }) {
            RoutinePlanRow(position: position, name: exercise?.name ?? "Ejercicio no disponible",
                           line: routineItemLine(item, letter: position.letter),
                           alternatives: alternatives.map(\.name), placement: exercise?.placement)
        }
    }
}

/// "o Elevaciones laterales en polea", under the main exercise of a
/// routine item.
private struct AlternativeLine: View {
    let name: String
    var size: CGFloat = 15
    @Environment(\.colors) private var c

    var body: some View {
        Text("o \(name)")
            .font(.text(size))
            .foregroundStyle(size < 15 ? c.ink3 : c.ink2)
            .lineLimit(1)
            .accessibilityLabel("Alternativa: \(name)")
    }
}

/// Create or edit a routine. Hold and drag to reorder, tap the cross or
/// swipe left to remove, tap a value to change it.
struct RoutineEditorScreen: View {
    /// Nil creates a new routine.
    let routine: Routine?
    let route: Route

    private struct Entry: Identifiable {
        let id: Int
        var item: RoutineItem
    }

    /// One row of the list: an exercise, or the two of a pair ("biserie").
    /// The pair is one row, so reordering can never split it.
    private struct Block: Identifiable {
        var a: Entry
        var b: Entry?

        var id: Int { a.id }
    }

    @Environment(GymRepository.self) private var repo
    @Environment(CatalogStore.self) private var catalog
    @Environment(\.colors) private var c
    @State private var name = ""
    @State private var blocks: [Block] = []
    @State private var nextKey = 0
    @State private var dirty = false
    @State private var saving = false
    @State private var didSetup = false
    @FocusState private var nameFocused: Bool

    private func change(_ apply: () -> Void) {
        apply()
        dirty = true
    }

    /// The items to save, with the pairs as groups.
    private var items: [RoutineItem] {
        var items: [RoutineItem] = []
        var group = 0
        for block in blocks {
            var a = block.a.item
            a.supersetGroup = nil
            if var b = block.b?.item {
                group += 1
                a.supersetGroup = group
                b.supersetGroup = group
                items += [a, b]
            } else {
                items.append(a)
            }
        }
        return items.normalizedSupersets()
    }

    private func load(_ items: [RoutineItem]) {
        let entries = items.enumerated().map { Entry(id: $0.offset, item: $0.element) }
        blocks = []
        for (i, entry) in entries.enumerated() {
            if let partner = items.partner(of: i) {
                if partner > i { blocks.append(Block(a: entry, b: entries[partner])) }
            } else {
                blocks.append(Block(a: entry))
            }
        }
        nextKey = entries.count
    }

    private func entry(_ key: Int) -> Entry? {
        for block in blocks {
            if block.a.id == key { return block.a }
            if let b = block.b, b.id == key { return b }
        }
        return nil
    }

    private func update(_ key: Int, _ item: RoutineItem) {
        guard let i = blocks.firstIndex(where: { $0.a.id == key || $0.b?.id == key }) else { return }
        change {
            if blocks[i].a.id == key {
                blocks[i].a.item = item
            } else {
                blocks[i].b?.item = item
            }
        }
    }

    /// Removing one of a pair leaves the other as a normal exercise.
    private func remove(_ key: Int) {
        guard let i = blocks.firstIndex(where: { $0.a.id == key || $0.b?.id == key }) else { return }
        change {
            if blocks[i].b?.id == key {
                blocks[i].b = nil
            } else if let b = blocks[i].b {
                blocks[i] = Block(a: b)
            } else {
                blocks.remove(at: i)
            }
        }
    }

    /// The block the one at `i` can be paired with: the next, if neither is
    /// already a pair and they are different exercises.
    private func pairable(_ i: Int) -> Entry? {
        guard blocks.indices.contains(i + 1), blocks[i].b == nil, blocks[i + 1].b == nil,
              blocks[i].a.item.exerciseId != blocks[i + 1].a.item.exerciseId else { return nil }
        return blocks[i + 1].a
    }

    private func pair(_ id: Int) {
        guard let i = blocks.firstIndex(where: { $0.id == id }), let next = pairable(i) else { return }
        change {
            blocks[i].b = next
            blocks.remove(at: i + 1)
        }
    }

    private func split(_ id: Int) {
        guard let i = blocks.firstIndex(where: { $0.id == id }), let b = blocks[i].b else { return }
        change {
            blocks[i].b = nil
            blocks.insert(Block(a: b), at: i + 1)
        }
    }

    /// The main exercise of the other one in the pair: it cannot be an
    /// alternative too.
    private func partnerExerciseId(of key: Int) -> String? {
        for block in blocks {
            guard let b = block.b else { continue }
            if block.a.id == key { return b.item.exerciseId }
            if b.id == key { return block.a.item.exerciseId }
        }
        return nil
    }

    private func save() {
        let trimmed = name.trimmed
        if trimmed.isEmpty {
            showMessage("Ponle un nombre a la rutina.")
            return
        }
        saving = true
        repo.saveRoutine(Routine(id: routine?.id ?? "", name: trimmed, items: items))
        dirty = false
        Router.shared.pop()
    }

    private func leave() {
        Task {
            if dirty {
                let discard = await confirm(
                    title: "¿Descartar cambios?",
                    message: "Lo que cambiaste en esta rutina no se guardará.",
                    confirmLabel: "Descartar",
                    cancelLabel: "Seguir editando",
                    destructive: true
                )
                guard discard else { return }
            }
            dirty = false
            Router.shared.pop()
        }
    }

    private func delete() {
        guard let routine else { return }
        Task {
            let ok = await confirm(
                title: "¿Eliminar \"\(routine.name)\"?",
                message: "El historial de sesiones con esta rutina se conserva.",
                confirmLabel: "Eliminar",
                destructive: true
            )
            guard ok else { return }
            repo.deleteRoutine(routine.id)
            dirty = false
            Router.shared.popToStart(of: repo.client)
        }
    }

    private func addExercises() {
        let trimmed = name.trimmed
        Router.shared.pickExercises(title: trimmed.isEmpty ? "Agregar ejercicios" : "Agregar a \(trimmed)") {
            picked in
            guard !picked.isEmpty else { return }
            change {
                for exercise in picked {
                    blocks.append(Block(a: Entry(id: nextKey, item: RoutineItem(
                        exerciseId: exercise.id,
                        weightKg: exercise.equipment == .bodyweight ? nil : repo.lastWeight(exercise.id) ?? 20
                    ))))
                    nextKey += 1
                }
            }
        }
    }

    /// Exercises the user can do instead of the one at `key`, with the same
    /// plan.
    private func addAlternatives(to key: Int) {
        guard let entry = self.entry(key) else { return }
        let room = RoutineItem.maxAlternatives - entry.item.alternativeIds.count
        guard room > 0 else {
            showMessage("Puedes poner hasta \(RoutineItem.maxAlternatives) alternativas.")
            return
        }
        let mainName = catalog.exercise(entry.item.exerciseId)?.name ?? "este ejercicio"
        Router.shared.pickExercises(title: "Alternativas a \(mainName)") { picked in
            let partnerId = partnerExerciseId(of: key)
            let ids = picked.map(\.id).filter { $0 != entry.item.exerciseId && $0 != partnerId }
            if let partnerId, picked.contains(where: { $0.id == partnerId }) {
                showMessage("\(exerciseName(partnerId)) ya es parte de la biserie.")
            }
            guard !ids.isEmpty, var item = self.entry(key)?.item else { return }
            let before = item.alternativeIds
            item.alternativeIds = before + ids
            update(key, item)
            if before.count + ids.count > RoutineItem.maxAlternatives {
                showMessage("Se agregaron las primeras \(RoutineItem.maxAlternatives) alternativas.")
            }
        }
    }

    private func exerciseName(_ id: String) -> String { catalog.exercise(id)?.name ?? id }

    private func fields(_ entry: Entry, letter: String? = nil, handleLabel: String? = nil,
                        wideRest: String? = nil, pairName: String? = nil, onPair: (() -> Void)? = nil) -> some View {
        EditorFields(
            name: exerciseName(entry.item.exerciseId),
            item: entry.item,
            alternativeNames: entry.item.alternativeIds.map(exerciseName),
            letter: letter,
            handleLabel: handleLabel,
            wideRest: wideRest,
            pairName: pairName,
            onChanged: { update(entry.id, $0) },
            onAddAlternative: { addAlternatives(to: entry.id) },
            onPair: onPair,
            onRemove: { remove(entry.id) }
        )
    }

    private func row(_ i: Int, _ block: Block) -> some View {
        let nameA = exerciseName(block.a.item.exerciseId)
        return Group {
            if let b = block.b {
                pairCard(block, b, handleLabel: "Mantén presionado y arrastra para reordenar la biserie: "
                    + "\(nameA) y \(exerciseName(b.item.exerciseId))")
            } else {
                let next = pairable(i)
                fields(block.a, handleLabel: "Mantén presionado y arrastra para reordenar: \(nameA)",
                       pairName: next.map { exerciseName($0.item.exerciseId) },
                       onPair: next == nil ? nil : { pair(block.id) })
                    .padding(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                    .container(bleed: 12)
            }
        }
        .padding(EdgeInsets(top: 0, leading: kGutter, bottom: 16, trailing: kGutter))
    }

    private func pairCard(_ block: Block, _ b: Entry, handleLabel: String) -> some View {
        let names = [block.a, b].map { exerciseName($0.item.exerciseId) }
        let notes = pairNotes(block.a.item, b.item)
        return VStack(alignment: .leading, spacing: 0) {
            SectionTitle("Biserie").padding(.bottom, 8)
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 8) {
                    DragHandle(label: handleLabel)
                    VStack(spacing: 0) {
                        // A rests on its own only in the sets B does not have.
                        pairEntry(block.a, letter: "A",
                                  wideRest: block.a.item.sets > b.item.sets ? "Descanso series de más" : nil)
                        pairEntry(b, letter: "B", wideRest: "Descanso tras la ronda")
                    }
                }
                .padding(EdgeInsets(top: 8, leading: 12, bottom: 4, trailing: 12))
                RowDivider()
                Pressable(action: { split(block.id) }, label: "Separar biserie: \(names[0]) y \(names[1])") {
                    Text("Separar biserie")
                        .font(.text(17, .semibold))
                        .foregroundStyle(c.ink)
                        .frame(maxWidth: .infinity, minHeight: 56)
                }
            }
            .container()
            if !notes.isEmpty {
                NoteBox(notes.joined(separator: "\n"),
                        icon: placements(block.a.item, b.item) == nil ? nil : .sensor)
                    .padding(.top, 16)
            }
        }
    }

    /// One exercise of a pair, with its badge and the line to the other.
    private func pairEntry(_ entry: Entry, letter: String, wideRest: String?) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 0) {
                Rectangle().fill(letter == "B" ? c.control : .clear).frame(width: 2, height: 10)
                LetterBadge(letter)
                Rectangle().fill(letter == "A" ? c.control : .clear).frame(width: 2)
                    .frame(maxHeight: .infinity)
            }
            .frame(width: 24)
            .accessibilityHidden(true)
            fields(entry, letter: letter, wideRest: wideRest)
                .padding(.bottom, letter == "A" ? 12 : 0)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Where the sensor goes in A and in B, when both are known.
    private func placements(_ a: RoutineItem, _ b: RoutineItem) -> (SensorPlacement, SensorPlacement)? {
        guard let from = catalog.exercise(a.exerciseId)?.placement,
              let to = catalog.exercise(b.exerciseId)?.placement else { return nil }
        return (from, to)
    }

    /// Informative only: none of these stops the pair from being saved.
    private func pairNotes(_ a: RoutineItem, _ b: RoutineItem) -> [String] {
        var notes: [String] = []
        if let (from, to) = placements(a, b) {
            switch (from, to) {
            case (.arm, .arm), (.body, .body):
                notes.append("El sensor se queda en el mismo lugar.")
            case (.equipment, .equipment):
                notes.append("Si cambias de máquina o barra, mueve el sensor entre A y B.")
            default:
                notes.append("Entre A y B tendrás que mover el sensor: de \(from.label.lowercased()) "
                    + "a \(to.label.lowercased()).")
            }
        }
        let extra = abs(a.sets - b.sets)
        if extra > 0 {
            notes.append("\(a.sets > b.sets ? "A" : "B") tiene \(extra) \(plural(extra, "serie", "series")) más: "
                + "\(plural(extra, "se hace sola", "se hacen solas")) al final.")
        }
        return notes
    }

    var body: some View {
        VStack(spacing: 0) {
            ModalHeader(title: routine == nil ? "Nueva rutina" : "Editar rutina", onCancel: leave,
                        actionLabel: "Guardar", onAction: saving ? nil : save)
            List {
                AppTextField(label: "Nombre", hint: "Nombre de la rutina", text: $name, focus: $nameFocused)
                    .padding(EdgeInsets(top: 12, leading: kGutter, bottom: 24, trailing: kGutter))
                    .clearListRow()
                    .moveDisabled(true)
                if !blocks.isEmpty {
                    SectionTitle("Ejercicios")
                        .padding(EdgeInsets(top: 0, leading: kGutter, bottom: 8, trailing: kGutter))
                        .clearListRow()
                        .moveDisabled(true)
                }
                ForEach(Array(blocks.enumerated()), id: \.element.id) { i, block in
                    row(i, block)
                        .clearListRow()
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            // A pair has no swipe: each exercise has its cross.
                            if block.b == nil {
                                Button {
                                    remove(block.id)
                                } label: {
                                    Text("Eliminar")
                                }
                                // The system label is white in both themes.
                                .tint(Color(hex: 0xB3261E))
                            }
                        }
                }
                .onMove { from, to in change { blocks.move(fromOffsets: from, toOffset: to) } }

                ListCard {
                    ListRow("Agregar ejercicio", icon: .plus, action: addExercises)
                    if routine != nil {
                        RowDivider(inset: 52)
                        ListRow("Eliminar rutina", icon: .trash, titleColor: c.red, action: delete)
                    }
                }
                .padding(EdgeInsets(top: 0, leading: kGutter, bottom: 24, trailing: kGutter))
                .clearListRow()
                .moveDisabled(true)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .scrollDismissesKeyboard(.immediately)
        }
        .onChange(of: name) { _, _ in if didSetup { dirty = true } }
        .blocksBack(route, dirty)
        .onAppear {
            guard !didSetup else { return }
            name = routine?.name ?? ""
            load((routine?.items ?? []).normalizedSupersets())
            DispatchQueue.main.async { didSetup = true }
        }
    }
}

/// The plan of one exercise: values, alternatives and the button to pair it.
private struct EditorFields: View {
    let name: String
    let item: RoutineItem
    let alternativeNames: [String]
    /// "A" or "B" in a pair.
    let letter: String?
    /// With a label, the handle to reorder goes next to the name.
    let handleLabel: String?
    /// In a pair the rest takes its own row under this title; nil hides it.
    let wideRest: String?
    /// The exercise `onPair` would pair this one with.
    let pairName: String?
    let onChanged: (RoutineItem) -> Void
    let onAddAlternative: () -> Void
    let onPair: (() -> Void)?
    let onRemove: () -> Void
    @Environment(\.colors) private var c
    @AppStorage(WeightUnit.storageKey) private var weightUnit: WeightUnit = .kg

    var body: some View {
        if let letter {
            content
                .accessibilityElement(children: .contain)
                .accessibilityLabel("\(letter), \(name)")
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if let handleLabel { DragHandle(label: handleLabel) }
                Text(name)
                    .font(.text(17, .semibold))
                    .foregroundStyle(c.ink)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Pressable(action: onRemove, label: "Quitar \(name) de la rutina") {
                    AppIcon(.close, size: 20, color: c.ink3)
                        .frame(width: 44, height: 44)
                }
                .padding(.trailing, -8)
            }
            .padding(.bottom, 4)
            HStack(spacing: 6) {
                Cell(label: "Series", value: "\(item.sets)") {
                    if let v = await askInt("Series", item.sets, min: 1, max: 20) {
                        var copy = item
                        copy.sets = v
                        onChanged(copy)
                    }
                }
                Cell(label: "Reps", value: "\(item.reps)") {
                    if let v = await askInt("Repeticiones", item.reps, min: 1, max: 100) {
                        var copy = item
                        copy.reps = v
                        onChanged(copy)
                    }
                }
                Cell(label: "Peso", value: item.weightKg.map { "\(weightUnit.format(kg: $0)) \(weightUnit.rawValue)" } ?? "Corp.") {
                    if let entry = await askWeight(initial: item.weightKg, maxKg: 500) {
                        var copy = item
                        copy.weightKg = entry.kg
                        onChanged(copy)
                    }
                }
                if letter == nil { restCell("Descanso") }
            }
            if let wideRest { restCell(wideRest, wide: true).padding(.top, 8) }
            alternatives
        }
    }

    private func restCell(_ label: String, wide: Bool = false) -> some View {
        Cell(label: label, value: formatClock(item.restSeconds), wide: wide) {
            if let v = await askRest(item.restSeconds) {
                var copy = item
                copy.restSeconds = v
                onChanged(copy)
            }
        }
    }
}

extension EditorFields {
    /// Each alternative with a cross to remove it, the button to add more and
    /// the one to pair the exercise with the next.
    private var alternatives: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(zip(item.alternativeIds, alternativeNames)), id: \.0) { id, altName in
                HStack(spacing: 8) {
                    AlternativeLine(name: altName)
                    Spacer(minLength: 0)
                    Pressable(action: {
                        var copy = item
                        copy.alternativeIds.removeAll { $0 == id }
                        onChanged(copy)
                    }, label: "Quitar la alternativa \(altName)") {
                        AppIcon(.close, size: 16, color: c.ink3)
                            .frame(width: 44, height: 44)
                    }
                    .padding(.trailing, -8)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    alternativeButton
                    Spacer(minLength: 0)
                    pairButton
                }
                VStack(alignment: .leading, spacing: 0) {
                    alternativeButton
                    pairButton
                }
            }
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private var alternativeButton: some View {
        if item.alternativeIds.count < RoutineItem.maxAlternatives {
            textButton(item.alternativeIds.isEmpty ? "Agregar alternativa" : "Otra alternativa",
                       label: "Agregar una alternativa a \(name)", action: onAddAlternative)
        }
    }

    @ViewBuilder
    private var pairButton: some View {
        if let onPair {
            textButton("Biserie con el siguiente",
                       label: "Hacer biserie con el siguiente: \(pairName ?? "")", action: onPair)
        }
    }

    private func textButton(_ text: String, label: String, action: @escaping () -> Void) -> some View {
        Pressable(action: action, label: label) {
            Text(text)
                .font(.text(15, .semibold))
                .foregroundStyle(c.ink)
                .lineLimit(1)
                .frame(minHeight: 44)
        }
    }
}

private struct DragHandle: View {
    let label: String
    @Environment(\.colors) private var c

    var body: some View {
        AppIcon(.dragHandle, color: c.ink3)
            .frame(width: 24, height: 44)
            .accessibilityElement()
            .accessibilityLabel(label)
    }
}

/// A value of the plan, to tap and change. The wide one takes a whole row.
private struct Cell: View {
    let label: String
    let value: String
    var wide = false
    let onTap: () async -> Void
    @Environment(\.colors) private var c

    var body: some View {
        Pressable(action: { Task { await onTap() } }, label: "\(label): \(value). Cambiar") {
            Group {
                if wide {
                    HStack(spacing: 8) {
                        Text(label).font(.text(13, .medium)).foregroundStyle(c.ink2)
                        Spacer(minLength: 0)
                        Text(value).font(.text(15, .semibold)).monospacedDigit().foregroundStyle(c.ink)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                } else {
                    VStack(spacing: 2) {
                        Text(label).font(.text(12, .medium)).foregroundStyle(c.ink2)
                        Text(value).font(.text(17, .semibold)).monospacedDigit().foregroundStyle(c.ink)
                    }
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity)
                    .frame(height: 56)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .background(c.fill, in: RoundedRectangle(cornerRadius: kFieldRadius))
        }
    }
}

// MARK: - Value dialogs

/// Small dialog with one text field. Returns the parsed value, or nil if
/// cancelled.
@MainActor
private func askValue<T>(title: String, initial: String, hint: String, keyboard: UIKeyboardType,
                         error: String, footnote: String? = nil, parse: @escaping (String) -> T?) async -> T? {
    await OverlayCenter.shared.dialog { finish in
        AnyView(ValueDialog(title: title, initial: initial, hint: hint, keyboard: keyboard, error: error,
                            footnote: footnote, parse: parse, finish: finish))
    }
}

private struct ValueDialog<T>: View {
    let title: String
    let initial: String
    let hint: String
    let keyboard: UIKeyboardType
    let error: String
    let footnote: String?
    let parse: (String) -> T?
    let finish: (T?) -> Void

    @Environment(\.colors) private var c
    @State private var text = ""
    @State private var message: String?
    @FocusState private var focused: Bool

    private func submit() {
        if let value = parse(text.trimmed) {
            finish(value)
        } else {
            message = error
        }
    }

    var body: some View {
        AppDialog(title: title) {
            VStack(alignment: .leading, spacing: 0) {
                TextField("", text: $text, prompt: Text(hint).foregroundStyle(c.ink3))
                    .keyboardType(keyboard)
                    .focused($focused)
                    .onSubmit(submit)
                    .onChange(of: text) { _, value in
                        // Digits and separators only.
                        let filtered = value.filter { "0123456789.,:".contains($0) }
                        if filtered != value { text = filtered }
                    }
                    .modifier(FieldBox(focused: focused))
                    .overlay {
                        if message != nil {
                            RoundedRectangle(cornerRadius: kFieldRadius).strokeBorder(c.red, lineWidth: 2)
                        }
                    }
                if let message {
                    HStack(spacing: 6) {
                        AppIcon(.warning, size: 16, color: c.red)
                        Text(message).font(.text(13)).foregroundStyle(c.red)
                    }
                    .padding(.top, 8)
                }
                if let footnote {
                    Text(footnote).font(.text(13)).foregroundStyle(c.ink2).padding(.top, 8)
                }
            }
        } actions: {
            SecondaryButton("Cancelar", height: 44) { finish(nil) }
            PrimaryButton("Guardar", height: 44, action: submit)
        }
        .onAppear {
            text = initial
            focused = true
        }
    }
}

@MainActor
private func askInt(_ title: String, _ initial: Int, min: Int, max: Int) async -> Int? {
    await askValue(title: title, initial: "\(initial)", hint: "\(initial)", keyboard: .numberPad,
                   error: "Entre \(min) y \(max).") { text in
        guard let v = Int(text), v >= min, v <= max else { return nil }
        return v
    }
}

@MainActor
private func askRest(_ initial: Int) async -> Int? {
    await askValue(title: "Descanso", initial: formatClock(initial), hint: "1:30",
                   keyboard: .numbersAndPunctuation, error: "Usa minutos:segundos, por ejemplo 1:30.",
                   footnote: "Minutos y segundos, por ejemplo 1:30.") { text in
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        var seconds: Int?
        if parts.count == 1 {
            seconds = Int(parts[0])
        } else if parts.count == 2 {
            let m = parts[0].isEmpty ? 0 : Int(parts[0])
            let s = Int(parts[1])
            if let m, let s, s < 60 { seconds = m * 60 + s }
        }
        guard let seconds, seconds >= 0, seconds <= 900 else { return nil }
        return seconds
    }
}
