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

struct RoutinesTab: View {
    @Environment(GymRepository.self) private var repo
    @Environment(\.colors) private var c
    /// "Ordenar": the list turns into one to move routines up and down.
    @State private var ordering = false

    var body: some View {
        VStack(spacing: 0) {
            TabHeader(title: "Rutinas")
            if ordering {
                RoutineOrderList { ordering = false }
            } else {
                list
            }
        }
        .onChange(of: repo.routines.count) { _, n in
            if n < 2 { ordering = false }
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if repo.routines.count > 1 {
                        HStack {
                            Spacer()
                            Pressable(action: { ordering = true }, label: "Ordenar las rutinas") {
                                HStack(spacing: 6) {
                                    AppIcon(.dragHandle, size: 18, color: c.ink)
                                    Text("Ordenar").font(.text(15, .semibold)).foregroundStyle(c.ink)
                                }
                                .frame(minHeight: 44)
                            }
                        }
                    }
                    Rule()
                    if repo.routines.isEmpty && repo.lastSyncedAt == nil && repo.syncStatus != .idle {
                        Text(repo.syncStatus == .syncing
                            ? "Cargando tus rutinas…"
                            : "No se pudieron cargar tus rutinas. Revisa tu internet; se reintenta solo.")
                            .font(.text(16))
                            .foregroundStyle(c.ink2)
                            .padding(.vertical, 24)
                    }
                    ForEach(repo.routines) { routine in
                        Pressable(action: { Router.shared.push(.routineDetail(routine.id)) }) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(routine.name)
                                    .font(.text(26, .medium))
                                    .foregroundStyle(c.ink)
                                    .lineLimit(1)
                                Text(routineSubtitle(routine))
                                    .font(.text(15))
                                    .foregroundStyle(c.ink2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: 96)
                            .bottomRule(c.line)
                        }
                    }
                    Pressable(action: { Router.shared.push(.routineEditor(nil)) }) {
                        HStack(spacing: 12) {
                            AppIcon(.plus, color: c.ink)
                            Text("Nueva rutina").font(.text(18, .semibold)).foregroundStyle(c.ink)
                            Spacer(minLength: 0)
                        }
                        .frame(height: 72)
                        .bottomRule(c.line)
                    }
                    Pressable(action: { Router.shared.push(.routineLibrary) },
                              label: "Biblioteca de rutinas: programas para copiar") {
                        HStack(spacing: 12) {
                            AppIcon(.barbell, color: c.ink)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Biblioteca de rutinas").font(.text(18, .semibold)).foregroundStyle(c.ink)
                                Text("Programas conocidos para copiar.").font(.text(14)).foregroundStyle(c.ink2)
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(height: 72)
                    }
                }
                .padding(.horizontal, kGutter)
            }
            Pressable(action: { Router.shared.homeTab = 1 }) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Entrenamiento libre").font(.text(17, .semibold)).foregroundStyle(c.ink)
                    Text("Sin rutina. Eliges ejercicios sobre la marcha.")
                        .font(.text(14))
                        .foregroundStyle(c.ink2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 92)
                .topRule(c.line)
            }
            .padding(.horizontal, kGutter)
        }
    }
}

/// The routines, to put in order: drag a row by its handle, or use the
/// arrows. Every move is saved right away; "Listo" only closes.
private struct RoutineOrderList: View {
    let onDone: () -> Void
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
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Arrastra desde ☰ o usa las flechas. La primera queda arriba.")
                    .font(.text(14))
                    .foregroundStyle(c.ink2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                TextAction(label: "Listo", colorKey: \.ink, weight: .semibold, action: onDone)
            }
            .padding(.horizontal, kGutter)
            List {
                ForEach(Array(routines.enumerated()), id: \.element.id) { i, routine in
                    HStack(spacing: 4) {
                        AppIcon(.dragHandle, color: c.ink2)
                            .frame(width: 44, height: 72)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(routine.name)
                                .font(.text(20, .medium))
                                .foregroundStyle(c.ink)
                                .lineLimit(1)
                            Text(routineSubtitle(routine))
                                .font(.text(14))
                                .foregroundStyle(c.ink2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        arrow(.arrowUp, "Subir \(routine.name)", i > 0 ? { step(i, by: -1) } : nil)
                        arrow(.arrowDown, "Bajar \(routine.name)",
                              i < routines.count - 1 ? { step(i, by: 1) } : nil)
                    }
                    .padding(.trailing, kGutter - 8)
                    .bottomRule(c.line)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(c.bg)
                }
                .onMove(perform: move)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
        }
    }

    private func arrow(_ icon: AppIconKind, _ label: String, _ action: (() -> Void)?) -> some View {
        Pressable(action: action, label: label) {
            AppIcon(icon, size: 20, color: c.ink)
                .frame(width: 44, height: 44)
                .background(c.surface, in: RoundedRectangle(cornerRadius: kRadius))
                .opacity(action == nil ? 0.3 : 1)
        }
    }
}

struct RoutineDetailScreen: View {
    let routineId: String
    @Environment(GymRepository.self) private var repo
    @Environment(SensorService.self) private var sensor
    @Environment(\.colors) private var c

    var body: some View {
        if let routine = repo.routine(routineId) {
            let items = routine.items
            let positions = routinePositions(items)
            VStack(spacing: 0) {
                BackHeader()
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Spacer().frame(height: 8)
                        Text(routine.name)
                            .font(.text(36, .medium))
                            .foregroundStyle(c.ink)
                        Spacer().frame(height: 6)
                        Text(routineSubtitle(routine)).font(.text(16)).foregroundStyle(c.ink2)
                        Spacer().frame(height: 20)
                        HStack(spacing: 8) {
                            SmallButton("Editar") { Router.shared.push(.routineEditor(routine)) }
                            SmallButton("Duplicar") {
                                let copy = repo.duplicateRoutine(routine.id)
                                Router.shared.replaceTop(with: .routineDetail(copy.id))
                                showMessage("Rutina duplicada.")
                            }
                            SmallButton("Progreso") { Router.shared.push(.routineProgress(routine.id)) }
                        }
                        Spacer().frame(height: 12)
                        if items.isEmpty {
                            Text("Esta rutina no tiene ejercicios. Agrégalos desde Editar.")
                                .font(.text(16))
                                .foregroundStyle(c.ink2)
                                .padding(.top, 24)
                        }
                        ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                            ItemRow(position: positions[i], item: item, exercise: repo.exercise(item.exerciseId),
                                    alternatives: item.alternativeIds.compactMap(repo.exercise),
                                    last: i == items.count - 1)
                        }
                    }
                    .padding(.horizontal, kGutter)
                }
                PrimaryButton("Empezar entrenamiento", action: items.isEmpty ? nil : {
                    startRoutine(routine, repo: repo, sensor: sensor)
                })
                .padding(EdgeInsets(top: 16, leading: kGutter, bottom: 32, trailing: kGutter))
            }
        } else {
            // Deleted from the editor.
            Color.clear
        }
    }
}

private struct ItemRow: View {
    let position: RoutinePosition
    let item: RoutineItem
    let exercise: Exercise?
    let alternatives: [Exercise]
    let last: Bool
    @Environment(\.colors) private var c

    var body: some View {
        Pressable(action: exercise.map { e in {
            Router.shared.push(.exerciseDetail(e, options: alternatives.isEmpty ? [] : [e] + alternatives))
        } }) {
            HStack(spacing: 0) {
                Text("\(position.number)\(position.letter ?? "")")
                    .font(.number(22))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .foregroundStyle(c.ink3)
                    .frame(width: 32, alignment: .leading)
                    .accessibilityLabel(position.letter.map { "Biserie \(position.number), \($0)" }
                        ?? "\(position.number)")
                VStack(alignment: .leading, spacing: 4) {
                    if position.letter == "A" {
                        AppLabel("Biserie", color: c.ink2, size: 11).accessibilityHidden(true)
                    }
                    Text(exercise?.name ?? "Ejercicio no disponible")
                        .font(.text(19, .medium))
                        .foregroundStyle(c.ink)
                        .lineLimit(1)
                    ForEach(alternatives) { alternative in
                        AlternativeLine(name: alternative.name)
                    }
                    Text(routineItemLine(item, letter: position.letter))
                        .font(.text(15))
                        .foregroundStyle(c.ink2)
                        .lineLimit(position.letter == nil ? 1 : 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let exercise { PlacementTag(placement: exercise.placement) }
            }
            .padding(.vertical, 16)
            .frame(minHeight: 84)
            .topRule(c.line)
            .bottomRule(c.line, visible: last)
        }
    }
}

/// "o Elevaciones laterales en polea", under the main exercise of a
/// routine item.
private struct AlternativeLine: View {
    let name: String
    var size: CGFloat = 16
    @Environment(\.colors) private var c

    var body: some View {
        (Text("o ").foregroundColor(c.ink3) + Text(name).foregroundColor(c.ink2))
            .font(.text(size))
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
                    cancelLabel: "Seguir editando"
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
                confirmLabel: "Eliminar"
            )
            guard ok else { return }
            repo.deleteRoutine(routine.id)
            dirty = false
            Router.shared.popToFirst()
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
        let mainName = repo.exercise(entry.item.exerciseId)?.name ?? "este ejercicio"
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

    private func exerciseName(_ id: String) -> String { repo.exercise(id)?.name ?? id }

    private func fields(_ entry: Entry, letter: String? = nil, wideRest: String? = nil,
                        pairName: String? = nil, onPair: (() -> Void)? = nil) -> some View {
        EditorFields(
            name: exerciseName(entry.item.exerciseId),
            item: entry.item,
            alternativeNames: entry.item.alternativeIds.map(exerciseName),
            letter: letter,
            wideRest: wideRest,
            pairName: pairName,
            onChanged: { update(entry.id, $0) },
            onAddAlternative: { addAlternatives(to: entry.id) },
            onPair: onPair,
            onRemove: { remove(entry.id) }
        )
    }

    private func row(_ i: Int, _ block: Block) -> some View {
        HStack(spacing: 4) {
            let nameA = exerciseName(block.a.item.exerciseId)
            if let b = block.b {
                AppIcon(.dragHandle, color: c.ink2)
                    .frame(width: 44, height: 64)
                    .accessibilityElement()
                    .accessibilityLabel("Mantén presionado y arrastra para reordenar la biserie: "
                        + "\(nameA) y \(exerciseName(b.item.exerciseId))")
                pairFields(block, b)
            } else {
                AppIcon(.dragHandle, color: c.ink2)
                    .frame(width: 44, height: 64)
                    .accessibilityLabel("Mantén presionado y arrastra para reordenar: \(nameA)")
                let next = pairable(i)
                fields(block.a, pairName: next.map { exerciseName($0.item.exerciseId) },
                       onPair: next == nil ? nil : { pair(block.id) })
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, kGutter)
        .padding(.vertical, 14)
        .background(c.bg)
        .bottomRule(c.line)
    }

    private func pairFields(_ block: Block, _ b: Entry) -> some View {
        let names = [block.a, b].map { exerciseName($0.item.exerciseId) }
        return VStack(alignment: .leading, spacing: 12) {
            AppLabel("Biserie", color: c.ink2)
            // A rests on its own only in the sets B does not have.
            fields(block.a, letter: "A",
                   wideRest: block.a.item.sets > b.item.sets ? "Descanso de las series de más" : nil)
            Rule()
            fields(b, letter: "B", wideRest: "Descanso tras la ronda")
            ForEach(pairNotes(block.a.item, b.item), id: \.self) { note in
                Text(note)
                    .font(.text(14))
                    .foregroundStyle(c.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Pressable(action: { split(block.id) }, label: "Separar biserie: \(names[0]) y \(names[1])") {
                HStack(spacing: 6) {
                    AppIcon(.minus, size: 16, color: c.ink2)
                    Text("Separar biserie")
                        .font(.text(14, .semibold))
                        .foregroundStyle(c.ink2)
                }
                .frame(minHeight: 44)
            }
        }
    }

    /// Informative only: none of these stops the pair from being saved.
    private func pairNotes(_ a: RoutineItem, _ b: RoutineItem) -> [String] {
        var notes: [String] = []
        let extra = abs(a.sets - b.sets)
        if extra > 0 {
            notes.append("\(a.sets > b.sets ? "A" : "B") tiene \(extra) \(plural(extra, "serie", "series")) más: "
                + "\(plural(extra, "se hace sola", "se hacen solas")) al final.")
        }
        if let from = repo.exercise(a.exerciseId)?.placement, let to = repo.exercise(b.exerciseId)?.placement {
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
        return notes
    }

    var body: some View {
        VStack(spacing: 0) {
            ModalHeader(title: routine == nil ? "Nueva rutina" : "Editar rutina", onCancel: leave,
                        actionLabel: "Guardar", onAction: saving ? nil : save)
            VStack(alignment: .leading, spacing: 4) {
                AppLabel("Nombre")
                TextField("", text: $name, prompt: Text("Nombre de la rutina").foregroundStyle(c.ink3))
                    .font(.text(26, .medium))
                    .foregroundStyle(c.ink)
                    .tint(c.ink)
                    .textInputAutocapitalization(.sentences)
                    .focused($nameFocused)
                    .padding(.vertical, 10)
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .fill(nameFocused ? c.ink : c.control)
                            .frame(height: nameFocused ? 1.5 : 1)
                    }
                    .onChange(of: name) { _, _ in if didSetup { dirty = true } }
            }
            .padding(EdgeInsets(top: 12, leading: kGutter, bottom: 16, trailing: kGutter))
            Rule()
            List {
                ForEach(Array(blocks.enumerated()), id: \.element.id) { i, block in
                    row(i, block)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(c.bg)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            // A pair has no swipe: each exercise has its cross.
                            if block.b == nil {
                                Button {
                                    remove(block.id)
                                } label: {
                                    Text("Eliminar")
                                }
                                .tint(c.btnBg)
                            }
                        }
                }
                .onMove { from, to in change { blocks.move(fromOffsets: from, toOffset: to) } }

                VStack(spacing: 16) {
                    SecondaryButton("Agregar ejercicio", icon: .plus, action: addExercises)
                    if routine != nil {
                        TextAction(label: "Eliminar rutina", action: delete)
                    }
                }
                .padding(EdgeInsets(top: 24, leading: kGutter, bottom: 24, trailing: kGutter))
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(c.bg)
                .moveDisabled(true)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .scrollDismissesKeyboard(.immediately)
        }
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
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if let letter {
                    Text(letter)
                        .font(.number(21))
                        .foregroundStyle(c.ink)
                }
                Text(name)
                    .font(.text(17, .medium))
                    .foregroundStyle(c.ink)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Pressable(action: onRemove, label: "Quitar \(name) de la rutina") {
                    AppIcon(.close, size: 20, color: c.ink2)
                        .frame(width: 44, height: 32)
                }
                .padding(.trailing, -12)
            }
            .frame(height: 24)
            HStack(spacing: 8) {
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
            if let wideRest { restCell(wideRest) }
            alternatives
        }
    }

    private func restCell(_ label: String) -> some View {
        Cell(label: label, value: formatClock(item.restSeconds)) {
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
                    AlternativeLine(name: altName, size: 15)
                    Spacer(minLength: 0)
                    Pressable(action: {
                        var copy = item
                        copy.alternativeIds.removeAll { $0 == id }
                        onChanged(copy)
                    }, label: "Quitar la alternativa \(altName)") {
                        AppIcon(.close, size: 18, color: c.ink2)
                            .frame(width: 44, height: 36)
                    }
                    .padding(.trailing, -12)
                }
                .frame(height: 36)
            }
            if item.alternativeIds.count < RoutineItem.maxAlternatives {
                Pressable(action: onAddAlternative, label: "Agregar una alternativa a \(name)") {
                    HStack(spacing: 6) {
                        AppIcon(.plus, size: 16, color: c.ink2)
                        Text(item.alternativeIds.isEmpty ? "Agregar alternativa" : "Otra alternativa")
                            .font(.text(14, .semibold))
                            .foregroundStyle(c.ink2)
                    }
                    .frame(minHeight: 36)
                }
            }
            if let onPair {
                Pressable(action: onPair, label: "Hacer biserie con el siguiente: \(pairName ?? "")") {
                    HStack(spacing: 6) {
                        AppIcon(.plus, size: 16, color: c.ink2)
                        Text("Hacer biserie con el siguiente")
                            .font(.text(14, .semibold))
                            .foregroundStyle(c.ink2)
                    }
                    .frame(minHeight: 44)
                }
            }
        }
    }
}

private struct Cell: View {
    let label: String
    let value: String
    let onTap: () async -> Void
    @Environment(\.colors) private var c

    var body: some View {
        Pressable(action: { Task { await onTap() } }, label: "\(label): \(value). Cambiar") {
            VStack(alignment: .leading, spacing: 2) {
                AppLabel(label, color: c.ink2, size: 10).lineLimit(1)
                Text(value)
                    .font(.number(21))
                    .foregroundStyle(c.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 52)
            .background(c.surface, in: RoundedRectangle(cornerRadius: kRadius))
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
                    .font(.number(40))
                    .foregroundStyle(c.ink)
                    .tint(c.ink)
                    .keyboardType(keyboard)
                    .focused($focused)
                    .onSubmit(submit)
                    .onChange(of: text) { _, value in
                        // Digits and separators only.
                        let filtered = value.filter { "0123456789.,:".contains($0) }
                        if filtered != value { text = filtered }
                    }
                    .padding(.vertical, 8)
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .fill(message != nil ? Color.red : (focused ? c.ink : c.control))
                            .frame(height: focused ? 2 : 1)
                    }
                if let message {
                    Text(message).font(.text(12)).foregroundStyle(Color.red).padding(.top, 6)
                }
                if let footnote {
                    Text(footnote).font(.text(14)).foregroundStyle(c.ink2).padding(.top, 8)
                }
            }
        } actions: {
            TextAction(label: "Cancelar") { finish(nil) }
            TextAction(label: "Listo", colorKey: \.ink, weight: .semibold, action: submit)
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
