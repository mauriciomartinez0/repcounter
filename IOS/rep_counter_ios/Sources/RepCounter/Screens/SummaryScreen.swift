// "Sesión completada". Also opened from Historial for past sessions.
//
// Tapping an exercise opens its sets, each with the movement the sensor
// recorded, so the last set (which has no rest screen after it) can be fixed
// too. Reps and weight can be changed and a set can be deleted. Right after a
// workout the corrections go up with the session on "Listo"; from Historial
// each one goes up as it is made, and the whole workout can be deleted. A set
// can come up short of the plan (12, 10, 9…) and the sensor can also miss or
// double-count a rep; either way the history should hold what was really
// done.

import SwiftUI

struct SummaryScreen: View {
    let justFinished: Bool
    let route: Route
    @State private var session: WorkoutSession

    @Environment(GymRepository.self) private var repo
    @Environment(CatalogStore.self) private var catalog
    @Environment(WorkoutCenter.self) private var workouts
    @Environment(\.colors) private var c

    init(session: WorkoutSession, justFinished: Bool, route: Route) {
        _session = State(initialValue: session)
        self.justFinished = justFinished
        self.route = route
    }

    /// A trainer sees a client's session the client recorded, but cannot
    /// change it (the server would refuse).
    private var canChange: Bool { justFinished || repo.canChange(session) }

    private func edit(_ exerciseId: String, _ name: String, sets: [SetRecord]? = nil) {
        guard canChange else {
            showMessage("Este entrenamiento lo registró tu cliente: solo puedes verlo.")
            return
        }
        Task {
            await editExerciseSets(
                exerciseName: name,
                sets: sets ?? session.sets.filter { $0.exerciseId == exerciseId }
            ) { corrected in apply(corrected, to: exerciseId) }
        }
    }

    /// Puts the corrected sets of one exercise back in the session and saves.
    private func apply(_ corrected: [SetRecord], to exerciseId: String) {
        let sets = replacingSets(of: exerciseId, in: session.sets, with: corrected)
        var updated = session
        updated.sets = sets
        session = updated
        if justFinished {
            repo.saveSession(updated)
        } else if updated.sets.isEmpty {
            // The last set went: the workout goes with it.
            repo.deleteSession(updated.id)
            Router.shared.pop()
            showMessage("Se eliminó el entrenamiento.")
        } else {
            repo.editSession(updated)
        }
    }

    /// An exercise that was done but not recorded (the sensor was off, or
    /// it was done without it). Starts with one set like the last time it
    /// was done, and opens it to adjust.
    private func addExercise() {
        Router.shared.pickExercises(title: "Agregar ejercicio", single: true) { picked in
            guard let exercise = picked.first else { return }
            if session.sets.contains(where: { $0.exerciseId == exercise.id }) {
                // Already in the session: add to it there instead.
                edit(exercise.id, exercise.name)
                return
            }
            let before = repo.historyFor(exercise.id).last { $0.0.id != session.id }?.1.last
            let first = SetRecord(
                exerciseId: exercise.id, setNumber: 1, reps: before?.reps ?? 10, targetReps: nil,
                weightKg: before?.weightKg, meanVelocity: nil, rangeDegrees: nil,
                completedAt: session.endedAt
            )
            apply([first], to: exercise.id)
            edit(exercise.id, exercise.name, sets: [first])
        }
    }

    /// The day and time it started and how long it lasted, for a session
    /// entered on the wrong day or with the phone's clock off.
    private func editDate() {
        Task {
            guard let (start, minutes) = await askSessionTime(start: session.startedAt,
                                                              minutes: wholeMinutes(session.duration))
            else { return }
            let updated = session.rescheduled(start: min(start, Date()), minutes: minutes)
            guard updated != session else { return }
            session = updated
            if justFinished {
                repo.saveSession(updated)
            } else {
                repo.editSession(updated)
            }
        }
    }

    /// Free workouts only: a routine's sessions keep the routine's name.
    private func rename() {
        Task {
            guard let name = await askSessionName(initial: session.title) else { return }
            guard name != session.title else { return }
            var updated = session
            updated.title = name
            session = updated
            if justFinished {
                repo.saveSession(updated)
            } else {
                repo.editSession(updated)
            }
        }
    }

    /// Two free workouts that were really one (the app closed, or the
    /// sensor was reconnected as a new workout).
    private func merge() {
        Task {
            let candidates = repo.mergeCandidates(for: session)
            guard let other = await pickSessionToMerge(candidates) else { return }
            if session.sets.count + other.sets.count > WorkoutSession.maxSets {
                showMessage("Juntos pasan de \(WorkoutSession.maxSets) series; no se pueden unir.")
                return
            }
            let merged = session.merged(with: other)
            let sure = await confirm(
                title: "¿Unir los entrenamientos?",
                message: "\"\(other.title)\" del \(formatDayLower(other.startedAt)) se suma a este: "
                    + "queda uno solo, \"\(merged.title)\", de \(formatTime(merged.startedAt)) "
                    + "a \(formatTime(merged.endedAt)), con \(merged.sets.count) series.",
                confirmLabel: "Unir"
            )
            guard sure else { return }
            session = repo.mergeSessions(session, other)
            showMessage("Entrenamientos unidos.")
        }
    }

    private func deleteWorkout() {
        Task {
            let sure = await confirm(
                title: "¿Eliminar este entrenamiento?",
                message: "Se quita del historial y del progreso, también en tus otros teléfonos.",
                confirmLabel: "Eliminar",
                destructive: true
            )
            guard sure else { return }
            repo.deleteSession(session.id)
            Router.shared.pop()
        }
    }

    private func close() {
        if justFinished {
            if session.sets.isEmpty {
                // Every set was deleted: there is nothing to keep.
                repo.discardSession(session.id)
            } else {
                // Corrections are over: now it can go to the server.
                repo.commitSession(session.id)
            }
            Router.shared.blocked.remove(route)
            if let next = workouts.next {
                // Someone else is still training: back to them.
                Router.shared.replaceTop(with: .workout(next.spec))
            } else {
                Router.shared.popToStart(of: repo.client)
            }
        } else {
            Router.shared.pop()
        }
    }

    var body: some View {
        let previous = repo.previousSession(session)
        let minutes = wholeMinutes(session.duration)
        let exerciseIds = session.exerciseIds
        let countText = session.plannedExercises > 0
            ? "\(exerciseIds.count) de \(session.plannedExercises) ejercicios"
            : "\(exerciseIds.count) \(plural(exerciseIds.count, "ejercicio", "ejercicios"))"

        VStack(spacing: 0) {
            if !justFinished { BackHeader() }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    heading(countText)
                        .padding(.bottom, 8)

                    HStack(spacing: 12) {
                        StatTile(
                            label: "Volumen total", value: formatNumber(session.volumeKg), unit: "kg",
                            footnote: previous.map { "\(formatSigned(session.volumeKg - $0.volumeKg)) kg" }
                        )
                        .frame(maxWidth: .infinity)
                        StatTile(
                            label: "Duración", value: "\(minutes)", unit: "min",
                            footnote: previous.map {
                                "\(formatSigned(Double(minutes - wholeMinutes($0.duration)))) min"
                            }
                        )
                        .frame(maxWidth: .infinity)
                    }
                    if let previous {
                        Text("Comparado con la última vez: \(formatDayLower(previous.startedAt)).")
                            .font(.text(13))
                            .foregroundStyle(c.ink2)
                            .padding(.top, 12)
                    }

                    SectionTitle("Ejercicios")
                        .padding(.top, 28)
                        .padding(.bottom, 8)
                    if !exerciseIds.isEmpty {
                        ListCard {
                            ForEach(Array(exerciseIds.enumerated()), id: \.element) { i, id in
                                let name = catalog.exercise(id)?.name ?? id
                                SummaryExerciseRow(
                                    name: name,
                                    sets: session.sets.filter { $0.exerciseId == id },
                                    last: i == exerciseIds.count - 1,
                                    onTap: { edit(id, name) }
                                )
                            }
                        }
                    }
                    if !canChange {
                        NoteBox("Lo registró tu cliente: puedes verlo, pero no cambiarlo ni eliminarlo.")
                            .padding(.top, 12)
                    } else if justFinished && session.sets.isEmpty {
                        NoteBox("Eliminaste todas las series: al tocar Listo no se guarda el entrenamiento.",
                                kind: .warning, icon: .warning)
                    } else {
                        Text(session.sets.contains { $0.trace != nil }
                            ? "Toca un ejercicio para editarlo: ver el recorrido de cada serie, cambiar repeticiones y peso, agregar o eliminar series."
                            : "Toca un ejercicio para editarlo: cambiar repeticiones y peso, agregar o eliminar series.")
                            .font(.text(13))
                            .foregroundStyle(c.ink2)
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                    }

                    if canChange {
                        ListCard {
                            ListRow("Agregar ejercicio", icon: .plus, action: addExercise)
                                .accessibilityLabel("Agregar un ejercicio que no quedó registrado")
                            if !justFinished && session.isFree
                                && !repo.mergeCandidates(for: session, limit: 1).isEmpty {
                                RowDivider(inset: 52)
                                ListRow("Unir con otro entrenamiento libre", icon: .link, action: merge)
                            }
                        }
                        .padding(.top, 12)
                    }

                    if !justFinished && canChange {
                        ListCard {
                            ListRow("Eliminar entrenamiento", icon: .trash, titleColor: c.red, action: deleteWorkout)
                        }
                        .padding(.top, 24)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EdgeInsets(top: justFinished ? 20 : 8, leading: kGutter, bottom: 24, trailing: kGutter))
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if justFinished {
                PrimaryButton("Listo", action: close)
                    .padding(EdgeInsets(top: 8, leading: kGutter, bottom: 12, trailing: kGutter))
                    .background(c.bg.ignoresSafeArea(edges: .bottom))
            }
        }
        .blocksBack(route, justFinished)
    }

    /// Title and date. Both open to edit; only free workouts can be renamed.
    private func heading(_ countText: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if justFinished {
                Text("Sesión completada")
                    .font(.text(15, .semibold))
                    .foregroundStyle(c.ink2)
                    .padding(.bottom, 4)
            }
            if session.isFree && canChange {
                Pressable(action: rename, label: "\(session.title). Cambiar el nombre") {
                    HStack(spacing: 10) {
                        ScreenTitle(session.title)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        AppIcon(.edit, size: 22, color: c.ink2)
                            .frame(width: 44, height: 44, alignment: .trailing)
                    }
                }
            } else {
                ScreenTitle(session.title)
            }
            Pressable(action: canChange ? editDate : nil, label: "\(formatDay(session.startedAt)), "
                      + "\(formatTime(session.startedAt)), \(countText)" + (canChange ? ". Cambiar la fecha" : "")) {
                HStack(spacing: 8) {
                    Text("\(formatDay(session.startedAt)) · \(formatTime(session.startedAt)) · \(countText)")
                        .font(.text(15))
                        .foregroundStyle(c.ink2)
                        .multilineTextAlignment(.leading)
                    if canChange { AppIcon(.edit, size: 16, color: c.ink2) }
                }
                .frame(minHeight: 44, alignment: .leading)
            }
            if let recorder = recorderLabel(session, in: repo) {
                Text(recorder)
                    .font(.text(13, .medium))
                    .foregroundStyle(c.ink3)
            }
        }
    }
}

/// How the sets of one exercise went.
///
/// When every set matched (same reps, same weight, target met) it reads like
/// the plan: "4 × 8 · 60 kg". Otherwise each set is listed so a drop-off is
/// visible: "60 kg: 12, 10, 9, 8", or "60 kg: 12, 10 · 55 kg: 9, 8" when the
/// weight changed between sets.
struct SetsDescription {
    let compact: Bool
    let text: String
    /// The target when every set had the same one.
    let target: Int?
    let missedTarget: Bool

    init(_ sets: [SetRecord]) {
        let uniform = sets.allSatisfy {
            $0.reps == sets[0].reps && $0.weightKg == sets[0].weightKg
                && ($0.targetReps == nil || $0.reps >= $0.targetReps!)
        }
        compact = uniform
        text = uniform ? formatSetsSummary(sets.count, sets[0].reps, sets[0].weightKg) : Self.perSet(sets)
        let first = sets[0].targetReps
        target = sets.allSatisfy { $0.targetReps == first } ? first : nil
        missedTarget = sets.contains { $0.targetReps != nil && $0.reps < $0.targetReps! }
    }

    private static func perSet(_ sets: [SetRecord]) -> String {
        // Consecutive sets with the same weight share one label.
        var groups: [(Double?, [Int])] = []
        for s in sets {
            if let last = groups.last, last.0 == s.weightKg {
                groups[groups.count - 1].1.append(s.reps)
            } else {
                groups.append((s.weightKg, [s.reps]))
            }
        }
        return groups.map { kg, reps in
            "\(kg == nil ? "corporal" : "\(formatKg(kg!)) kg"): \(reps.map(String.init).joined(separator: ", "))"
        }.joined(separator: " · ")
    }
}

struct SummaryExerciseRow: View {
    let name: String
    let sets: [SetRecord]
    let last: Bool
    let onTap: () -> Void
    @Environment(\.colors) private var c

    var body: some View {
        let d = SetsDescription(sets)
        let detail = d.text + (d.missedTarget && d.target != nil ? " · objetivo \(d.target!)" : "")
        Pressable(action: onTap, label: "Editar \(name)") {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.text(17))
                        .foregroundStyle(c.ink)
                    Text(detail)
                        .font(.text(13))
                        .foregroundStyle(c.ink2)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                // The pencil says the row opens to edit, not just to look.
                AppIcon(.edit, size: 20, color: c.ink2)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 68)
        }
        .accessibilityValue("\(sets.count) \(plural(sets.count, "serie", "series")), \(detail)")
        if !last { RowDivider() }
    }
}

// MARK: - Corrections

/// New name for a free workout. Nil if dismissed.
@MainActor
func askSessionName(initial: String) async -> String? {
    await OverlayCenter.shared.sheet { finish in
        AnyView(SessionNameSheet(initial: initial, finish: finish))
    }
}

private struct SessionNameSheet: View {
    let initial: String
    let finish: (String?) -> Void
    @State private var text: String?
    @FocusState private var focused: Bool

    /// The API takes names of 1 to 100 characters.
    private static let maxLength = 100

    var body: some View {
        let binding = Binding(get: { text ?? initial },
                              set: { text = String($0.prefix(Self.maxLength)) })
        let name = binding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle("Nombre",
                       subtitle: "Para reconocerlo en el historial: “Pierna en casa”, “Brazos y hombros”.")
            Spacer().frame(height: 20)
            AppTextField(label: "Nombre del entrenamiento", hint: "Entrenamiento libre", text: binding,
                         focus: $focused, submitLabel: .done,
                         onSubmit: { if !name.isEmpty { finish(name) } })
            Spacer().frame(height: 28)
            PrimaryButton("Listo", action: name.isEmpty ? nil : { finish(name) })
        }
        .onAppear { focused = true }
    }
}

/// The free workout to join with the open one, from `candidates`. Nil if
/// dismissed.
@MainActor
func pickSessionToMerge(_ candidates: [WorkoutSession]) async -> WorkoutSession? {
    await OverlayCenter.shared.sheet { finish in
        AnyView(MergePickerSheet(candidates: candidates, finish: finish))
    }
}

// Sheets are shown by OverlayHost, at the root, so their environment has the
// user's own repository even over a client's screen: this one only reads the
// catalog, and the candidates come from the screen's repository.
private struct MergePickerSheet: View {
    let candidates: [WorkoutSession]
    let finish: (WorkoutSession?) -> Void
    @Environment(CatalogStore.self) private var catalog
    @Environment(\.colors) private var c

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle("Unir con…", subtitle: "Entrenamientos libres, primero los más cercanos en el tiempo.")
            Spacer().frame(height: 16)
            HeightCap(height: 360) {
                ViewThatFits(in: .vertical) {
                    list
                    ScrollView { list }
                }
            }
            Spacer().frame(height: 20)
            SecondaryButton("Cancelar", height: 56) { finish(nil) }
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            ForEach(candidates) { s in
                let names = s.exerciseIds.compactMap { catalog.exercise($0)?.name }
                let when = "\(formatDay(s.startedAt)) · \(formatTime(s.startedAt))"
                let count = "\(s.exerciseIds.count) \(plural(s.exerciseIds.count, "ejercicio", "ejercicios")) · "
                    + "\(s.sets.count) \(plural(s.sets.count, "serie", "series"))"
                Pressable(action: { finish(s) }, label: "\(s.title), \(when), \(count)") {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.title)
                            .font(.text(17))
                            .foregroundStyle(c.ink)
                            .lineLimit(1)
                        Text("\(when) · \(count)")
                            .font(.text(13))
                            .foregroundStyle(c.ink2)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        if !names.isEmpty {
                            Text(names.joined(separator: ", "))
                                .font(.text(13))
                                .foregroundStyle(c.ink2)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(minHeight: 68)
                }
                if s.id != candidates.last?.id { RowDivider() }
            }
        }
        .container(inSheet: true)
    }
}

/// When a session started and how long it lasted. Nil if dismissed.
@MainActor
func askSessionTime(start: Date, minutes: Int) async -> (Date, Int)? {
    await OverlayCenter.shared.sheet { finish in
        AnyView(SessionTimeSheet(initialStart: start, initialMinutes: minutes, finish: finish))
    }
}

private struct SessionTimeSheet: View {
    let initialStart: Date
    let initialMinutes: Int
    let finish: ((Date, Int)?) -> Void
    @State private var start: Date?
    @State private var minutes: Int?

    var body: some View {
        let currentStart = Binding(get: { start ?? initialStart }, set: { start = $0 })
        let currentMinutes = minutes ?? initialMinutes
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle("Fecha y hora", subtitle: "Cuándo empezaste y cuánto duró.")
            Spacer().frame(height: 16)
            SessionTimeFields(start: currentStart, minutes: currentMinutes, inSheet: true) { minutes = $0 }
            Spacer().frame(height: 28)
            PrimaryButton("Listo") { finish((currentStart.wrappedValue, currentMinutes)) }
        }
    }
}

/// Start (not in the future) and length in minutes, as a two-row card.
struct SessionTimeFields: View {
    @Binding var start: Date
    let minutes: Int
    /// Sheets have their own background: the card and buttons swap tones.
    var inSheet = false
    let onMinutes: (Int) -> Void
    @Environment(\.colors) private var c

    var body: some View {
        VStack(spacing: 0) {
            // The date and time do not always fit beside the label.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    rowLabel("Inicio", icon: .calendar)
                    Spacer(minLength: 0)
                    picker
                }
                VStack(alignment: .trailing, spacing: 8) {
                    rowLabel("Inicio", icon: .calendar)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    picker
                }
                .padding(.vertical, 8)
            }
            .frame(minHeight: 52)
            .padding(.horizontal, 16)
            RowDivider(inset: 52)
            HStack(spacing: 0) {
                rowLabel("Duración (min)", icon: .history)
                    .frame(maxWidth: .infinity, alignment: .leading)
                EditStepper(
                    decreaseLabel: "Quitar una de minutos", increaseLabel: "Sumar una de minutos",
                    buttonColor: inSheet ? c.sheetButton : c.fill,
                    centerWidth: 56,
                    decrease: minutes > 1 ? { onMinutes(minutes - 1) } : nil,
                    increase: minutes < 600 ? { onMinutes(minutes + 1) } : nil
                ) {
                    CountValue(value: minutes, label: "minutos", min: 1, max: 600, onChanged: onMinutes)
                }
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 60)
        }
        .container(inSheet: inSheet)
    }

    private var picker: some View {
        DatePicker("Inicio", selection: $start, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
            .labelsHidden()
            .tint(c.ink)
            .fixedSize()
    }

    private func rowLabel(_ text: String, icon: AppIconKind) -> some View {
        HStack(spacing: 12) {
            AppIcon(icon, size: 24, color: c.ink)
            Text(text)
                .font(.text(17))
                .foregroundStyle(c.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }
}

// MARK: - Sheet helpers

/// Round − and + around a value, sized so several line up in a column.
private struct EditStepper<Center: View>: View {
    let decreaseLabel: String
    let increaseLabel: String
    let buttonColor: Color
    var centerWidth: CGFloat = 98
    let decrease: (() -> Void)?
    let increase: (() -> Void)?
    @ViewBuilder let center: Center
    @Environment(\.colors) private var c

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            button(.minus, decreaseLabel, decrease)
            center.frame(width: centerWidth)
            button(.plus, increaseLabel, increase)
        }
    }

    private func button(_ icon: AppIconKind, _ label: String, _ action: (() -> Void)?) -> some View {
        Pressable(action: action, label: label) {
            AppIcon(icon, size: 20, color: c.ink)
                .frame(width: 44, height: 44)
                .background(buttonColor, in: Circle())
                .opacity(action == nil ? 0.4 : 1)
        }
    }
}

/// A whole number; tapping it types it.
private struct CountValue: View {
    let value: Int
    let label: String
    let min: Int
    let max: Int
    let onChanged: (Int) -> Void
    @Environment(\.colors) private var c

    var body: some View {
        Pressable(action: typeValue, label: "Escribir \(label)") {
            Text("\(value)")
                .font(.text(17, .semibold))
                .monospacedDigit()
                .foregroundStyle(c.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .accessibilityValue("\(value)")
    }

    private func typeValue() {
        Task {
            if let n = await askCount(title: label.prefix(1).uppercased() + label.dropFirst(),
                                      initial: value, min: min, max: max) {
                onChanged(n)
            }
        }
    }
}

/// The weight of one set, with the same steps and units as WeightStepper.
private struct WeightEditStepper: View {
    let valueKg: Double?
    let onChanged: (Double?) -> Void
    @Environment(\.colors) private var c
    @AppStorage(WeightUnit.storageKey) private var unit: WeightUnit = .kg

    /// The API takes up to 500 kg.
    private static let maxKg = 500.0

    var body: some View {
        EditStepper(
            decreaseLabel: "Bajar peso", increaseLabel: "Subir peso", buttonColor: c.sheetButton,
            decrease: valueKg.map { v in { onChanged(stepped(v, by: -unit.step)) } },
            increase: increase
        ) {
            VStack(spacing: 0) {
                Pressable(action: typeWeight, label: "Escribir el peso") {
                    Text(valueKg.map { "\(unit.format(kg: $0)) \(unit.rawValue)" } ?? "Corporal")
                        .font(.text(17, .semibold))
                        .monospacedDigit()
                        .foregroundStyle(c.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.bottom, 4)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .bottom)
                }
                .accessibilityValue(valueKg.map { "\(unit.format(kg: $0)) \(unit.rawValue)" } ?? "Corporal")
                // The same weight in the other unit; tap to use that one.
                Pressable(action: { tick(); unit = unit.other },
                          label: "Cambiar a \(unit.other == .kg ? "kilos" : "libras")") {
                    Text(valueKg.map { "\(unit.other.format(kg: $0)) \(unit.other.rawValue)" }
                         ?? "en \(unit.rawValue) · \(unit.other.rawValue)")
                        .font(.text(12, .medium))
                        .foregroundStyle(c.ink2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .top)
                }
            }
        }
    }

    private var increase: (() -> Void)? {
        guard let next = stepped(valueKg ?? 0, by: unit.step), next <= Self.maxKg else { return nil }
        return { onChanged(next) }
    }

    /// Same rounding as WeightStepper: 20,41 kg reads as 45 lb and +5 is 50.
    private func stepped(_ kg: Double, by delta: Double) -> Double? {
        let shown = (unit.fromKg(kg) * 100).rounded() / 100
        let next = (unit == .kg ? shown : (shown * 10).rounded() / 10) + delta
        return next <= 0 ? nil : unit.toKg(next)
    }

    private func typeWeight() {
        Task {
            if let entry = await askWeight(initial: valueKg, maxKg: Self.maxKg) { onChanged(entry.kg) }
        }
    }
}

/// `sets` with the sets of `exerciseId` swapped for `corrected`. They take
/// the exercise's places in order; deleted ones leave their last places
/// empty and added ones go right after its last set (or at the end, for an
/// exercise the list did not have).
func replacingSets(of exerciseId: String, in sets: [SetRecord], with corrected: [SetRecord]) -> [SetRecord] {
    let lastSlot = sets.lastIndex { $0.exerciseId == exerciseId }
    var remaining = corrected.makeIterator()
    var result: [SetRecord] = []
    for (i, s) in sets.enumerated() {
        if s.exerciseId == exerciseId {
            if let next = remaining.next() { result.append(next) }
        } else {
            result.append(s)
        }
        if i == lastSlot { while let extra = remaining.next() { result.append(extra) } }
    }
    while let extra = remaining.next() { result.append(extra) }
    return result
}

/// Reps of one set. Returns the corrected count, or nil if dismissed.
@MainActor
func askReps(title: String, initial: Int, target: Int?) async -> Int? {
    await OverlayCenter.shared.sheet { finish in
        AnyView(RepsSheet(title: title, initial: initial, target: target, finish: finish))
    }
}

private struct RepsSheet: View {
    let title: String
    let initial: Int
    let target: Int?
    let finish: (Int?) -> Void
    @Environment(\.colors) private var c
    @State private var value: Int?

    private static let maxReps = 999

    private func typeReps(_ current: Int) {
        Task {
            if let n = await askCount(title: "Repeticiones", initial: current, min: 0, max: Self.maxReps) {
                value = n
            }
        }
    }

    private func stepButton(_ icon: AppIconKind, _ label: String, _ action: (() -> Void)?) -> some View {
        Pressable(action: action, label: label) {
            AppIcon(icon, size: 28, color: c.ink)
                .frame(width: 72, height: 72)
                .background(c.fill, in: Circle())
                .opacity(action == nil ? 0.4 : 1)
        }
    }

    var body: some View {
        let current = value ?? initial
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle(title, subtitle: target == nil
                ? "Repeticiones que hiciste en esta serie."
                : "Repeticiones que hiciste. El objetivo era \(target!).")
            Spacer().frame(height: 24)
            HStack(spacing: 8) {
                stepButton(.minus, "Quitar una repetición", current > 0 ? { value = current - 1 } : nil)
                Pressable(action: { typeReps(current) }, label: "\(current) repeticiones. Toca para escribirlas.") {
                    Text("\(current)")
                        .font(.number(130))
                        .foregroundStyle(c.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .frame(maxWidth: .infinity)
                        .frame(height: 130)
                }
                stepButton(.plus, "Sumar una repetición", current < Self.maxReps ? { value = current + 1 } : nil)
            }
            Spacer().frame(height: 28)
            PrimaryButton("Listo") { finish(current) }
        }
    }
}

/// All the sets of one exercise in a session, each with its reps and weight,
/// and a way to delete it. `onChanged` receives the full, corrected list
/// every time something changes; a deleted set is simply not in it.
@MainActor
func editExerciseSets(exerciseName: String, sets: [SetRecord], onChanged: @escaping ([SetRecord]) -> Void) async {
    let _: Bool? = await OverlayCenter.shared.sheet { finish in
        AnyView(SetsSheet(exerciseName: exerciseName, initial: sets, onChanged: onChanged) { finish(true) })
    }
}

private struct SetsSheet: View {
    let exerciseName: String
    let initial: [SetRecord]
    let onChanged: ([SetRecord]) -> Void
    let done: () -> Void
    @Environment(\.colors) private var c
    @State private var current: [SetRecord]?

    var body: some View {
        let sets = current ?? initial
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle(exerciseName, subtitle: sets.contains { $0.trace != nil }
                ? "El recorrido que grabó el sensor en cada serie. Toca un número para escribirlo, o usa − y +."
                : "Toca un número para escribirlo, o usa − y +. Agrega las series que faltaron o elimina las que sobran.")
            Spacer().frame(height: 16)
            // Short lists sit in the sheet as they are; long ones scroll.
            HeightCap(height: 480) {
                ViewThatFits(in: .vertical) {
                    rows(sets)
                    ScrollView { rows(sets) }
                }
            }
            Pressable(action: sets.count < Self.maxSets ? { add(to: sets) } : nil, label: "Agregar una serie") {
                Text("Agregar serie")
                    .font(.text(17, .semibold))
                    .foregroundStyle(c.ink)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .opacity(sets.count < Self.maxSets ? 1 : 0.4)
            }
            PrimaryButton("Listo", height: 56, action: done)
        }
    }

    /// The API takes up to 100 sets of one exercise in a run.
    private static let maxSets = 100

    /// A set that was done but not counted: like the last one, numbered
    /// after it, without the sensor's readings.
    private func add(to sets: [SetRecord]) {
        guard let last = sets.last, sets.count < Self.maxSets else { return }
        let added = SetRecord(
            exerciseId: last.exerciseId, setNumber: min(100, last.setNumber + 1), reps: last.reps,
            targetReps: last.targetReps, weightKg: last.weightKg, meanVelocity: nil, rangeDegrees: nil,
            completedAt: last.completedAt.addingTimeInterval(1)
        )
        update(sets + [added])
    }

    private func update(_ updated: [SetRecord]) {
        current = updated
        onChanged(updated)
    }

    private func delete(at i: Int, in sets: [SetRecord]) {
        let s = sets[i]
        Task {
            let weight = s.weightKg.map { "\(formatKg($0)) kg" } ?? "peso corporal"
            let sure = await confirm(
                title: "¿Eliminar la serie \(s.setNumber)?",
                message: "Se quita del entrenamiento: \(s.reps) \(plural(s.reps, "repetición", "repeticiones")) "
                    + "con \(weight).",
                confirmLabel: "Eliminar",
                destructive: true
            )
            guard sure else { return }
            var updated = sets
            updated.remove(at: i)
            // The sets after it, in the same run, move up one number. A
            // routine can repeat the exercise; the next run keeps its own.
            for j in i..<updated.count {
                guard updated[j].setNumber == s.setNumber + (j - i) + 1 else { break }
                updated[j].setNumber -= 1
            }
            update(updated)
            if updated.isEmpty { done() }
        }
    }

    private func rows(_ sets: [SetRecord]) -> some View {
        VStack(spacing: 12) {
            ForEach(Array(sets.enumerated()), id: \.offset) { i, s in
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Text("Serie \(s.setNumber)").font(.text(17, .semibold)).foregroundStyle(c.ink)
                        if let target = s.targetReps {
                            Text("objetivo \(target)").font(.text(13)).foregroundStyle(c.ink2)
                        }
                        Spacer(minLength: 8)
                        TextAction(label: "Eliminar", color: c.red, weight: .semibold, size: 13) {
                            delete(at: i, in: sets)
                        }
                        .accessibilityLabel("Eliminar la serie \(s.setNumber)")
                    }
                    .frame(minHeight: 48)
                    if let trace = s.trace {
                        TraceChart(trace: trace, height: 60)
                            .padding(.bottom, 12)
                    }
                    HStack(spacing: 8) {
                        Text("Repeticiones").font(.text(15)).foregroundStyle(c.ink2)
                        Spacer(minLength: 0)
                        EditStepper(
                            decreaseLabel: "Quitar una de repeticiones",
                            increaseLabel: "Sumar una de repeticiones",
                            buttonColor: c.sheetButton,
                            decrease: s.reps > 0 ? { setReps(s.reps - 1, at: i, in: sets) } : nil,
                            increase: s.reps < 999 ? { setReps(s.reps + 1, at: i, in: sets) } : nil
                        ) {
                            CountValue(value: s.reps, label: "repeticiones", min: 0, max: 999) {
                                setReps($0, at: i, in: sets)
                            }
                        }
                    }
                    .padding(.bottom, 8)
                    HStack(alignment: .top, spacing: 8) {
                        Text("Peso").font(.text(15)).foregroundStyle(c.ink2).frame(height: 44)
                        Spacer(minLength: 0)
                        WeightEditStepper(valueKg: s.weightKg) { kg in
                            var updated = sets
                            updated[i].weightKg = kg
                            update(updated)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .container(inSheet: true)
            }
        }
    }

    private func setReps(_ reps: Int, at i: Int, in sets: [SetRecord]) {
        var updated = sets
        updated[i].reps = reps
        update(updated)
    }
}
