import SwiftUI

/// Starts a free workout (see `startRoutine` for routines). One person
/// trains one workout at a time: with one already in progress for them, it
/// asks first.
@MainActor
func startWorkout(_ spec: WorkoutSpec, sensor: SensorService, workouts: WorkoutCenter) {
    Task {
        guard let spec = await makeRoom(for: spec, workouts: workouts) else { return }
        openNewWorkout(spec, sensor: sensor, workouts: workouts)
    }
}

/// Makes sure the sensor is connected, then starts the workout and opens it.
/// Without the sensor, the connection screen starts it once connected. The
/// workout it replaces, if any, ends only then (see WorkoutCenter.start).
@MainActor
private func openNewWorkout(_ spec: WorkoutSpec, sensor: SensorService, workouts: WorkoutCenter) {
    if sensor.connected {
        // The person's workout in progress, if one appeared meanwhile.
        let started = workouts.start(spec)
        Router.shared.push(.workout(started?.spec ?? spec))
    } else {
        Router.shared.push(.connection(then: spec))
    }
}

/// Starts a routine, asking first which alternatives to do today if it has any.
/// The workout is recorded in `repo`'s account (a trainer's client, or the
/// user's own).
@MainActor
func startRoutine(_ routine: Routine, repo: GymRepository, sensor: SensorService, workouts: WorkoutCenter) {
    let items = routine.items
    let catalog = repo.catalog
    // As in the workout: items the catalog lacks are not done.
    let rows = items.indices.compactMap { i -> StartRow? in
        guard catalog.exercise(items[i].exerciseId) != nil else { return nil }
        let options = items[i].optionIds.compactMap(catalog.exercise)
        return options.count > 1 ? StartRow(id: i, options: options, partner: items.partner(of: i)) : nil
    }
    let planned = WorkoutSpec(kind: .routine(routine), client: repo.client)
    Task {
        // Before the alternatives: no point picking them to then go back to
        // the workout under way.
        guard var spec = await makeRoom(for: planned, workouts: workouts) else { return }
        if !rows.isEmpty {
            let choices: [Int: String]? = await OverlayCenter.shared.sheet { finish in
                AnyView(StartSheet(items: items, rows: rows, finish: finish))
            }
            guard let choices else { return }
            spec.choices = choices
        }
        openNewWorkout(spec, sensor: sensor, workouts: workouts)
    }
}

/// What to do with the workout already in progress for someone.
private enum RunningChoice {
    case resume, replace
}

/// `spec`, ready to start, or nil when it must not. With a workout already
/// in progress for the same person it asks: go back to it, end it and start
/// the new one, or neither. Ending it waits until the new one really starts
/// (`WorkoutSpec.replaces`): the alternatives or the connection can still be
/// cancelled.
@MainActor
private func makeRoom(for spec: WorkoutSpec, workouts: WorkoutCenter) async -> WorkoutSpec? {
    guard let running = workouts.workout(for: spec.client) else { return spec }
    let who = spec.client?.name
    let choice: RunningChoice? = await OverlayCenter.shared.dialog { finish in
        AnyView(AppDialog(title: who.map { "Ya hay un entrenamiento en curso para \($0)" }
                              ?? "Ya tienes un entrenamiento en curso",
                          stacked: true) {
            Text("\(running.title) · \(running.status). Si lo terminas, se guardan las series que ya "
                 + (who == nil ? "hiciste." : "hizo."))
                .font(.text(15))
                .modifier(InkColor(\.ink2))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        } actions: {
            PrimaryButton("Ir al entrenamiento", height: 44) { finish(.resume) }
            DestructiveButton("Terminarlo y empezar este", height: 44) { finish(.replace) }
            SecondaryButton("Cancelar", height: 44) { finish(nil) }
        })
    }
    switch choice {
    case .resume:
        showWorkout(running.spec)
        return nil
    case .replace:
        // No summary in between: what was done is saved as it is.
        var replacing = spec
        replacing.replaces = running.id
        return replacing
    case nil:
        return nil
    }
}

/// Opens the screen of a workout in progress: back to it if it is in the
/// stack, in place of the workout on screen (rebuilding the stack under its
/// owner), or else on top. It takes the sensor when its screen appears.
@MainActor
func showWorkout(_ spec: WorkoutSpec) {
    let router = Router.shared
    if let index = router.path.lastIndex(of: .workout(spec)) {
        router.path = Array(router.path.prefix(index + 1))
    } else if case .workout = router.top {
        // From one workout to another: no pile of workout screens.
        router.switchToWorkout(spec)
    } else {
        router.push(.workout(spec))
    }
}

/// A routine item with alternatives.
private struct StartRow: Identifiable {
    /// Index in the routine.
    let id: Int
    let options: [Exercise]
    /// The other item of its superset.
    let partner: Int?
}

/// "¿Qué vas a hacer hoy?": the alternative of each item, before starting.
private struct StartSheet: View {
    let items: [RoutineItem]
    let rows: [StartRow]
    let finish: ([Int: String]?) -> Void
    @Environment(\.colors) private var c
    @State private var choices: [Int: String] = [:]

    private func current(_ index: Int) -> String { choices[index] ?? items[index].exerciseId }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle("¿Qué vas a hacer hoy?",
                       subtitle: "Mismas series y repeticiones. Puedes cambiarlo después, antes de cada ejercicio.")
            HeightCap(height: 420) {
                ViewThatFits(in: .vertical) {
                    list
                    ScrollView { list }
                }
            }
            PrimaryButton("Empezar", height: 56) { finish(choices) }
                .padding(.top, 20)
        }
    }

    private var list: some View {
        // Numbered as in the routine: "1A" and "1B" in a superset.
        let positions = routinePositions(items)
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(rows) { row in
                SectionTitle("Ejercicio \(positions[row.id].number)\(positions[row.id].letter ?? "")")
                    .padding(.top, 16)
                // Not the one its superset partner is doing.
                let options = row.options.filter { $0.id == current(row.id) || $0.id != row.partner.map(current) }
                SheetCard {
                    ForEach(options) { option in
                        if option.id != options.first?.id { RowDivider(inset: 52) }
                        optionRow(option, in: row)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func optionRow(_ option: Exercise, in row: StartRow) -> some View {
        let selected = option.id == current(row.id)
        return ListRow(option.name, icon: option.equipment.icon, semibold: selected,
                       action: { tick(); choices[row.id] = option.id }) {
            if selected { AppIcon(.check, size: 22, color: c.ink).accessibilityHidden(true) }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Calibración → Contador → Descanso → … → Resumen, driven by the
/// controller's phase. The workout lives in the WorkoutCenter: leaving the
/// screen (back button or swipe) leaves it running in the background.
struct WorkoutFlowScreen: View {
    let spec: WorkoutSpec
    let route: Route

    @Environment(WorkoutCenter.self) private var center
    @Environment(\.colors) private var c
    @State private var closing = false

    private var workout: WorkoutController? { center.workout(id: spec.id)?.controller }

    /// The counter past its target, lime in both modes.
    private var hit: Bool { workout.map { $0.phase == .counting && $0.targetReached } ?? false }

    private func close() {
        guard workout != nil, !closing else { return }
        closing = true
        let session = center.finish(spec.id)
        guard let session else {
            // Nothing to show: back to another workout in progress, if any.
            if let next = center.next {
                Router.shared.switchToWorkout(next.spec)
            } else {
                Router.shared.pop()
            }
            return
        }
        tick()
        Router.shared.replaceTop(with: .summary(session, justFinished: true, client: spec.client))
    }

    /// Nothing left to do: on to the summary. Only for the workout that has
    /// the sensor: one switched away from can end in the background (its
    /// set closes) while its screen is still leaving, and must not replace
    /// the screen coming in.
    private func closeIfFinished() {
        guard workout?.phase == .finished, !closing, center.focusedId == spec.id else { return }
        close()
    }

    private func askToEnd() {
        guard let workout else { return }
        // While calibrating the board may still report an old count.
        let hasSets = !workout.records.isEmpty || workout.pausedReps != nil
            || ([.counting, .analyzing, .reviewing].contains(workout.phase) && workout.reps > 0)
        Task {
            let end = await confirm(
                title: "¿Terminar entrenamiento?",
                message: hasSets
                    ? "Se guardan las series que ya hiciste."
                    : "Todavía no hay series; no se guardará nada.",
                confirmLabel: "Terminar",
                cancelLabel: "Seguir",
                destructive: true
            )
            if end && !closing { close() }
        }
    }

    /// "Terminar": the exercise or the whole workout.
    private func askToFinish() {
        guard let workout, !closing, workout.phase != .finished else { return }
        guard !workout.isFree else { return askToEnd() }
        let options = workout.finishable
        Task {
            let choice: FinishChoice? = await OverlayCenter.shared.sheet { finish in
                AnyView(FinishSheet(workout: workout, options: options, finish: finish))
            }
            switch choice {
            case .exercise(let item): workout.finishExercise(item)
            case .workout: askToEnd()
            case nil: break
            }
        }
    }

    /// "Más": sensitivity and "Terminar".
    private func openMore() {
        guard let workout, !closing else { return }
        Task {
            let end: Bool? = await OverlayCenter.shared.sheet { finish in
                AnyView(MoreSheet(workout: workout, finish: finish))
            }
            if end == true { askToFinish() }
        }
    }

    private func pickExercise() {
        Router.shared.pickExercises(title: "Cambiar ejercicio", single: true) { picked in
            if let first = picked.first { workout?.changeExercise(first) }
        }
    }

    var body: some View {
        Group {
            if let workout {
                Group {
                    switch workout.phase {
                    case .calibrating: CalibrationView(workout: workout, onMore: openMore, onEnd: askToFinish)
                    case .counting: CounterView(workout: workout, onMore: openMore)
                    case .analyzing: AnalyzingView(workout: workout, onMore: openMore)
                    case .reviewing: ReviewView(workout: workout, onMore: openMore)
                    case .resting: RestView(workout: workout, onMore: openMore, onChangeExercise: pickExercise,
                                            onEnd: askToFinish)
                    case .transitioning: TransitionView(workout: workout, onMore: openMore, onEnd: askToFinish)
                    case .manual:
                        ManualSetView(workout: workout, onMore: openMore, onEnd: askToFinish)
                            .id(workout.records.count)
                    case .finished: Color.clear
                    }
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    if center.workouts.count > 1 {
                        // The lime screen is the same in both modes.
                        WorkoutSwitcher(current: spec.id)
                            .environment(\.colors, hit ? .light : c)
                    }
                }
                .background((hit ? c.hitBg : c.bg).ignoresSafeArea().animation(.linear(duration: 0.2), value: hit))
                .onChange(of: workout.phase, initial: true) { _, _ in closeIfFinished() }
            } else {
                Color.clear
            }
        }
        .onChange(of: hit, initial: true) { _, value in Router.shared.limeScreen = value }
        .onAppear {
            // Back from the connection screen.
            Router.shared.limeScreen = hit
            if center.workout(id: spec.id) != nil {
                // On screen, it takes the sensor.
                center.focus(spec.id)
                // It may have ended in the background.
                closeIfFinished()
            } else if !closing {
                let started = center.start(spec)
                if started == nil {
                    // It already ended: a route left behind under another screen.
                    Router.shared.pop()
                } else if let started, started.id != spec.id {
                    // The person already had one in progress: that one.
                    Router.shared.replaceTop(with: .workout(started.spec))
                }
            }
        }
        .onChange(of: workout?.lastCaptureId) { _, id in
            // Developer mode: right after the set, while it is fresh. Only for
            // the set that closed this capture: a manual one has none.
            guard let id, let workout, !workout.isManual, let last = workout.lastRecord else { return }
            // In a superset the next exercise is already on screen: say which.
            let done = workout.correctable.last
            let title = done.flatMap { done in
                done.letter.map { "\(setLabel($0, done.round, done.exercise)): ¿cuántas hiciste de verdad?" }
            } ?? "¿Cuántas hiciste de verdad?"
            Task {
                if let n = await askReps(title: title, initial: last.reps, target: nil) {
                    DevCaptureStore.shared.update(id, trueReps: n)
                }
            }
        }
        .onDisappear {
            Router.shared.limeScreen = false
            // Left (back, a chip), not just covered by the picker or the
            // connection screen: the workout goes on exactly as it was, set
            // under way included, but starts no new set until it is back.
            if !Router.shared.path.contains(route) { center.screenLeft(spec.id) }
        }
    }
}

// MARK: - Shared pieces

/// For a set that waits for the sensor while another person's set is being
/// counted with it: whose set pauses when this one takes it. `action`:
/// "empezar" or "usarlo", after "Al".
@MainActor
private func sensorBusyText(_ center: WorkoutCenter, action: String) -> String {
    guard let owner = center.owner else { return "El sensor está libre." }
    return owner.client.map {
        "\($0.name) está haciendo una serie con el sensor. Al \(action), su serie se pausa y sigue después."
    } ?? "Tu serie usa el sensor. Al \(action), se pausa y sigue después."
}

/// "A1 · Press de banca" in a superset, the plain name otherwise.
private func setLabel(_ letter: String?, _ round: Int, _ exercise: Exercise) -> String {
    letter.map { "\($0)\(round) · \(exercise.name)" } ?? exercise.name
}

private func weightText(_ kg: Double?) -> String {
    kg.map { "\(formatKg($0)) kg" } ?? "Peso corporal"
}

/// "8 repeticiones · 60 kg".
private func targetLine(_ reps: Int?, _ kg: Double?) -> String {
    "\(reps ?? 0) repeticiones · " + (kg.map { "\(formatKg($0)) kg" } ?? "peso corporal")
}

/// "Ronda 1 de 3" in a superset, "Serie 1 de 3" otherwise; "Serie 1" in free
/// training.
private func setLine(_ letter: String?, _ number: Int, of total: Int?) -> String {
    (letter == nil ? "Serie" : "Ronda") + " \(number)" + (total.map { " de \($0)" } ?? "")
}

/// Grouped rows inside a sheet, whose background is already `elevated`.
private struct SheetCard<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.colors) private var c

    var body: some View {
        VStack(spacing: 0) { content }
            .container(inSheet: true)
    }
}

/// Leaves the workout screen; the workout goes on in the background.
private struct WorkoutBackButton: View {
    var color: Color?
    var background: Color?
    @Environment(\.colors) private var c

    var body: some View {
        RoundButton(.back, label: "Volver", color: color, background: background ?? c.raised) {
            Router.shared.pop()
        }
        .accessibilityHint("El entrenamiento sigue en curso")
    }
}

/// Back and "Más" on the left, the sensor on the right.
private struct WorkoutBar: View {
    var title: String?
    var showsSensor = true
    let onMore: () -> Void
    @Environment(\.colors) private var c

    var body: some View {
        HStack(spacing: 12) {
            WorkoutBackButton()
            RoundButton(.more, label: "Más opciones", background: c.raised, action: onMore)
            if let title {
                Text(title)
                    .font(.text(17, .semibold))
                    .foregroundStyle(c.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
            if showsSensor { SensorBadge() }
        }
        .frame(height: 44)
    }
}

/// Exercise name with its superset letter.
private struct ExerciseTitle: View {
    let letter: String?
    let name: String
    var size: CGFloat = 22
    var weight: TextWeight = .semibold
    @Environment(\.colors) private var c

    var body: some View {
        HStack(spacing: 10) {
            if let letter { LetterBadge(letter) }
            Text(name)
                .font(.text(size, weight))
                .foregroundStyle(c.ink)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A number as big as its space allows. The font's line box is taller than
/// its digits, so the size comes from the digits.
private struct BigNumber: View {
    let text: String
    let maxSize: CGFloat
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let em = text.reduce(CGFloat(0)) { $0 + ($1 == ":" ? 0.26 : 0.46) }
            let size = max(20, min(maxSize, geo.size.height / 0.76, geo.size.width / max(em, 0.46)))
            Text(text)
                .font(.number(size))
                .tracking(-0.011 * size)
                .foregroundStyle(color)
                .lineLimit(1)
                .fixedSize()
                // The digits sit a little below the middle of the line.
                .offset(y: -0.05 * size)
                .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

/// Stack or plates: the gym's machine may not be loaded as the catalog says,
/// and the counting profile depends on it.
private struct LoadSwitch: View {
    let workout: WorkoutController
    let load: MachineLoad
    @Environment(\.colors) private var c

    var body: some View {
        HStack(spacing: 12) {
            Text("Carga").font(.text(15, .semibold)).foregroundStyle(c.ink2)
            Spacer(minLength: 0)
            TabSwitch(tabs: Array(MachineLoad.allCases), selected: load, label: \.label) { workout.setLoad($0) }
                .frame(maxWidth: 240)
        }
    }
}

private struct CalibrationView: View {
    let workout: WorkoutController
    let onMore: () -> Void
    let onEnd: () -> Void
    @Environment(WorkoutCenter.self) private var center
    @Environment(SensorService.self) private var sensor
    @Environment(\.colors) private var c

    private var subtitle: String {
        let set = setLine(workout.supersetLetter, workout.setNumber, of: workout.totalSets)
        return set + " · " + (workout.isFree ? weightText(workout.weightKg)
                                             : targetLine(workout.targetReps, workout.weightKg))
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkoutBar(onMore: onMore)
                .padding(.horizontal, kGutter)
            ViewThatFits(in: .vertical) {
                content
                ScrollView { content }
            }
            .frame(maxHeight: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BottomAction {
                SecondaryButton(workout.isFree ? "Terminar entrenamiento" : "Terminar", height: 56, action: onEnd)
            }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            ExerciseTitle(letter: workout.supersetLetter, name: workout.exercise.name)
                .padding(.top, 20)
            Text(subtitle)
                .font(.text(17))
                .foregroundStyle(c.ink2)
                .padding(.top, 6)
            if let paused = workout.pausedReps {
                // Switched to someone else mid-set: it goes on from there.
                NoteBox("Serie en pausa con \(paused) \(plural(paused, "repetición", "repeticiones")). "
                        + "Al calibrar, sigue contando desde ahí.", kind: .sensor, icon: .sensor)
                    .padding(.top, 16)
            }
            if workout.waitingForSensor {
                // Someone else's set is being counted: not taken without asking.
                VStack(spacing: 8) {
                    NoteBox(sensorBusyText(center, action: "usarlo"), kind: .warning, icon: .sensor)
                    PrimaryButton("Usar el sensor", height: 56, action: workout.takeSensor)
                }
                .padding(.top, 16)
            }
            FirmwareCheck(workout: workout) { outdated in
                if outdated { FirmwareNote(workout: workout).padding(.top, 16) }
            }
            Spacer(minLength: 20)
            status
                .frame(maxWidth: .infinity)
            Spacer(minLength: 20)
            if let load = workout.exercise.load {
                LoadSwitch(workout: workout, load: load)
                    .padding(.bottom, 16)
            }
            if !workout.isFree {
                ListCard {
                    if workout.swappableItem != nil {
                        ListRow("Cambiar por alternativa", icon: .swap, chevron: true,
                                action: { Task { await swapAlternative(workout) } })
                        RowDivider(inset: 52)
                    }
                    ListRow("Registrar sin sensor", icon: .edit, chevron: true, action: { workout.setManual(true) })
                }
            }
        }
        .padding(.horizontal, kGutter)
        .padding(.bottom, 8)
    }

    private var status: some View {
        VStack(spacing: 0) {
            Circle()
                .fill(c.raised)
                .overlay(Circle().strokeBorder(sensor.connected ? c.sensor : c.control, lineWidth: 2))
                .overlay {
                    Image(systemName: "hand.raised")
                        .font(.system(size: 48, weight: .light))
                        .foregroundStyle(c.ink)
                }
                .frame(width: 120, height: 120)
                .accessibilityHidden(true)
            Text("Quédate quieto en posición de inicio")
                .font(.text(28, .bold))
                .foregroundStyle(c.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 24)
            if sensor.connected {
                // The board does not report progress; this fills over the
                // usual time and waits near the end for its confirmation.
                CalibrationTrack().id(workout.exercise.id)
                    .frame(maxWidth: 250)
                    .padding(.top, 24)
                Text("Calibrando sensor")
                    .font(.text(15, .medium))
                    .foregroundStyle(c.ink2)
                    .padding(.top, 12)
            } else {
                Text("El sensor está desconectado.")
                    .font(.text(17))
                    .foregroundStyle(c.ink2)
                    .multilineTextAlignment(.center)
                    .padding(.top, 16)
                SecondaryButton("Conectar sensor", height: 56) { Router.shared.push(.connection(then: nil)) }
                    .padding(.top, 16)
            }
        }
    }
}

private struct CalibrationTrack: View {
    @Environment(\.colors) private var c
    @State private var value = 0.0

    var body: some View {
        ProgressTrack(value: value, height: 6, fill: c.sensor)
            .accessibilityHidden(true)
            .onAppear {
                withAnimation(.linear(duration: 1.5)) { value = 0.9 }
            }
    }
}

private struct CounterView: View {
    let workout: WorkoutController
    let onMore: () -> Void
    @Environment(SensorService.self) private var sensor
    @Environment(\.colors) private var c
    @State private var lastAngle = 0.0
    @State private var rising = true

    private var hit: Bool { workout.targetReached }

    var body: some View {
        VStack(spacing: 0) {
            bar
                .padding(.horizontal, kGutter)
            if !sensor.connected {
                DisconnectedBand(onManual: workout.isFree ? nil : { workout.setManual(true) })
                    .padding(.top, 8)
            }
            FirmwareCheck(workout: workout) { outdated in
                // The buttons are always there; the rest gives way.
                ViewThatFits(in: .vertical) {
                    portrait(outdated, minNumber: 120, showsLive: true)
                    portrait(outdated, minNumber: 72, showsLive: false)
                    landscape(outdated, showsLive: true)
                    landscape(outdated, showsLive: false)
                    ScrollView { portrait(outdated, minNumber: 120, showsLive: true) }
                }
                .frame(maxHeight: .infinity)
            }
            .padding(.horizontal, kGutter)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { buttons }
        .onChange(of: sensor.state.angleDegrees) { _, raw in
            // Direction from the angle trend, with a little hysteresis so noise
            // at the top or bottom does not flicker the arrow.
            let value = min(90, max(0, raw))
            if value > lastAngle + 0.8 {
                rising = true
                lastAngle = value
            } else if value < lastAngle - 0.8 {
                rising = false
                lastAngle = value
            }
        }
        .onChange(of: workout.reps) { old, new in
            if new > old { tick() }
        }
    }

    private func portrait(_ outdated: Bool, minNumber: CGFloat, showsLive: Bool) -> some View {
        VStack(spacing: 0) {
            meta.padding(.top, 14)
            if outdated { firmwareNote.padding(.top, 12) }
            number(min: minNumber).padding(.vertical, 12)
            if showsLive { LiveCard(workout: workout, hit: hit, rising: rising) }
        }
    }

    private func landscape(_ outdated: Bool, showsLive: Bool) -> some View {
        HStack(spacing: 24) {
            number(min: 64)
            VStack(spacing: 12) {
                meta
                if outdated { firmwareNote }
                if showsLive { LiveCard(workout: workout, hit: hit, rising: rising) }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 8)
    }

    private var meta: some View {
        VStack(alignment: .leading, spacing: 4) {
            ExerciseTitle(letter: workout.supersetLetter, name: workout.exercise.name)
                // The lime screen is the same in both modes.
                .environment(\.colors, hit ? .light : c)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(setLine(workout.supersetLetter, workout.setNumber, of: workout.totalSets))
                    .font(.text(17))
                    .foregroundStyle(hit ? c.hitInk : c.ink2)
                Spacer(minLength: 0)
                Text(weightText(workout.weightKg))
                    .font(.text(17, .semibold))
                    .foregroundStyle(hit ? c.hitInk : c.ink)
            }
            .lineLimit(1)
        }
    }

    private var firmwareNote: some View {
        Pressable(action: onMore) {
            NoteBox("Firmware desactualizado: el conteo no es fiable en este ejercicio.",
                    kind: .warning, icon: .warning)
        }
        .accessibilityHint("Abre más información")
    }

    private func number(min minHeight: CGFloat) -> some View {
        VStack(spacing: 4) {
            BigNumber(text: "\(workout.reps)", maxSize: 360, color: hit ? c.hitInk : c.ink)
                .frame(minHeight: minHeight, maxHeight: .infinity)
            goal
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(countLabel)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            if hit {
                HitButton(label: "Reiniciar", filled: false, action: workout.restartSet)
                    .frame(width: 124)
                HitButton(label: "Terminar serie", filled: true, action: workout.finishSet)
            } else {
                SecondaryButton("Reiniciar", height: 64, fontSize: 17, action: workout.restartSet)
                    .frame(width: 124)
                PrimaryButton("Terminar serie", height: 64, fontSize: 17, action: workout.finishSet)
            }
        }
        .padding(EdgeInsets(top: 12, leading: kGutter, bottom: 12, trailing: kGutter))
    }

    private var countLabel: String {
        let count = "\(workout.reps) \(plural(workout.reps, "repetición", "repeticiones"))"
        if hit { return "\(count). Objetivo cumplido." }
        return workout.targetReps.map { "\(count) de \($0)" } ?? count
    }

    @ViewBuilder
    private var bar: some View {
        if hit {
            HStack(spacing: 12) {
                WorkoutBackButton(color: c.hitInk, background: .clear)
                    .overlay(Circle().strokeBorder(c.hitInk, lineWidth: 1.5).allowsHitTesting(false))
                RoundButton(.more, label: "Más opciones", color: c.hitInk, background: .clear, action: onMore)
                    .overlay(Circle().strokeBorder(c.hitInk, lineWidth: 1.5).allowsHitTesting(false))
                Spacer(minLength: 0)
                HitSensorPill()
            }
            .frame(height: 44)
        } else {
            WorkoutBar(onMore: onMore)
        }
    }

    @ViewBuilder
    private var goal: some View {
        if hit {
            VStack(spacing: 2) {
                HStack(spacing: 12) {
                    AppIcon(.check, size: 32, color: c.hitInk, strokeWidth: 1.8)
                    Text("Objetivo cumplido")
                        .font(.number(40))
                        .foregroundStyle(c.hitInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Text("Termina o sigue sumando")
                    .font(.text(13))
                    .foregroundStyle(c.hitInk)
            }
        } else if let target = workout.targetReps {
            Text("de \(target)").font(.number(44)).foregroundStyle(c.ink2)
        } else {
            Text(plural(workout.reps, "repetición", "repeticiones"))
                .font(.text(22, .semibold))
                .foregroundStyle(c.ink2)
        }
    }
}

/// On the lime screen the sensor pill is black with lime text.
private struct HitSensorPill: View {
    @Environment(SensorService.self) private var sensor
    @Environment(\.colors) private var c

    var body: some View {
        let connected = sensor.connected
        let battery = connected ? sensor.batteryLevel : nil
        Pressable(action: connected ? nil : { Router.shared.push(.connection(then: nil)) }) {
            HStack(spacing: 8) {
                Circle()
                    .fill(connected ? c.hitBg : .clear)
                    .overlay(Circle().strokeBorder(c.hitBg, lineWidth: 1.5))
                    .frame(width: 10, height: 10)
                Text(connected ? "Sensor" : "Conectar").font(.text(13, .semibold))
                if let battery {
                    Text("\(battery) %").font(.text(13, battery <= 15 ? .semibold : .medium)).monospacedDigit()
                }
            }
            .foregroundStyle(c.hitBg)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(c.hitInk, in: Capsule())
            .frame(height: 44)
        }
        .accessibilityLabel(connected
            ? "Sensor conectado" + (battery.map { ", batería \($0) por ciento" } ?? "")
            : "Sensor sin conectar")
    }
}

/// On the lime screen the live card is always a dark box.
private struct LiveContainer: ViewModifier {
    let hit: Bool
    @Environment(\.colors) private var c

    func body(content: Content) -> some View {
        if hit {
            content.background(c.hitInk, in: RoundedRectangle(cornerRadius: kRadius))
        } else {
            content.container(bleed: 14)
        }
    }
}

private struct HitButton: View {
    let label: String
    let filled: Bool
    let action: () -> Void
    @Environment(\.colors) private var c

    var body: some View {
        Pressable(action: action) {
            Text(label)
                .font(.text(17, .semibold))
                .foregroundStyle(filled ? c.hitBg : c.hitInk)
                .frame(maxWidth: .infinity)
                .frame(height: 64)
                .background(filled ? c.hitInk : .clear, in: RoundedRectangle(cornerRadius: kRadius))
                .overlay(RoundedRectangle(cornerRadius: kRadius).strokeBorder(c.hitInk, lineWidth: 1.5))
        }
    }
}

private struct DisconnectedBand: View {
    /// Nil where the set cannot go on without the sensor (free workout).
    let onManual: (() -> Void)?
    @Environment(\.colors) private var c

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AppIcon(.warning, size: 24, color: c.red)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text("Sensor desconectado")
                    .font(.text(17, .semibold))
                    .foregroundStyle(c.red)
                HStack(spacing: 24) {
                    TextAction(label: "Reconectar", colorKey: \.ink, weight: .semibold, size: 15) {
                        Router.shared.push(.connection(then: nil))
                    }
                    if let onManual {
                        TextAction(label: "Seguir sin sensor", colorKey: \.ink, weight: .semibold, size: 15,
                                   action: onManual)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, kGutter)
        .padding(.top, 12)
        .background(c.redTint)
    }
}

/// Firmware profile that follows the height of a weight stack (cable and
/// selector machines), or of a bar that starts at the bottom (deadlift).
let kStackProfile = 2
/// The same, upside down, for a bar that starts at the top (bench press,
/// squat): the rep counts when the bar is back up.
let kBarFromTopProfile = 3

/// Profiles where the board follows the vertical movement instead of the
/// tilt: it sends the vertical speed where the angle usually goes, records
/// the set and can go over it when it closes.
func profileFollowsHeight(_ profile: Int) -> Bool {
    profile == kStackProfile || profile == kBarFromTopProfile
}

/// Which way it is moving, how far or how fast, and the last seconds of the
/// set as they happen: one wave per rep, so a short or missed rep shows right
/// away. The live angle against the threshold is the signal the counter runs
/// on: if the line never reaches it, the range of motion is short.
private struct LiveCard: View {
    let workout: WorkoutController
    let hit: Bool
    let rising: Bool
    @Environment(SensorService.self) private var sensor
    @Environment(\.colors) private var c

    var body: some View {
        let height = workout.followsHeight
        let raw = sensor.state.angleDegrees
        let angle = min(90, max(0, raw))
        let threshold = Double(workout.exercise.thresholdDegrees)
        // A few cm/s either way is noise, not movement.
        let direction = height ? (raw > 3 ? 1 : (raw < -3 ? -1 : 0)) : (rising ? 1 : -1)
        let still = workout.exercise.onWeightStack ? "Pila quieta" : "Barra quieta"
        let word = !sensor.connected ? "Sin señal" : (direction > 0 ? "Subiendo" : (direction < 0 ? "Bajando" : still))
        let value = !sensor.connected ? "—"
            : height ? "\(formatVelocity(abs(raw) / 100)) m/s"
            : "\(Int(angle.rounded()))° · umbral \(Int(threshold.rounded()))°"
        let reached = !height && angle >= threshold

        VStack(spacing: 4) {
            HStack(spacing: 6) {
                if sensor.connected && direction != 0 {
                    AppIcon(direction > 0 ? .arrowUp : .arrowDown, size: 18,
                            color: hit ? c.hitBg : c.ink2, strokeWidth: 2)
                }
                Text(word)
                    .font(.text(13, .medium))
                    .foregroundStyle(hit ? c.hitBg : c.ink2)
                Spacer(minLength: 8)
                Text(value)
                    .font(.text(13, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(hit ? c.hitBg : (reached && sensor.connected ? c.sensor : c.ink))
            }
            .lineLimit(1)
            .frame(height: 18)
            .accessibilityElement(children: .combine)
            LiveWave(trace: workout.liveTrace
                        ?? SetTrace(kind: height ? .height : .angle, sampleHz: TraceRecorder.sampleHz, values: []),
                     threshold: height ? nil : threshold, hit: hit, flat: !sensor.connected)
        }
        .padding(EdgeInsets(top: 10, leading: 14, bottom: 8, trailing: 14))
        .modifier(LiveContainer(hit: hit))
    }
}

/// The width is always `liveTraceSeconds` (the line grows from the left until
/// it fills them, then scrolls), and the scale never shrinks below a few cm or
/// degrees, so a still stack is a flat line instead of magnified noise.
private struct LiveWave: View {
    let trace: SetTrace
    let threshold: Double?
    let hit: Bool
    let flat: Bool
    @Environment(\.colors) private var c

    private func format(_ v: Double) -> String {
        trace.kind == .height ? "\(formatNumber(v.rounded())) cm" : "\(Int(v.rounded()))°"
    }

    var body: some View {
        let seconds = WorkoutController.liveTraceSeconds
        // The threshold is always inside the scale.
        let low = min(trace.values.min() ?? 0, threshold ?? .infinity)
        let high = max(trace.values.max() ?? 1, threshold ?? -.infinity)
        let minSpan: Double = trace.kind == .height ? 10 : 20
        let pad = max(0, minSpan - (high - low)) / 2
        let lo = trace.kind == .angle ? max(0, low - pad) : low - pad
        let hi = max(lo + minSpan, high + pad)
        VStack(spacing: 2) {
            Canvas { ctx, size in draw(ctx, size, lo: lo, hi: hi, seconds: Double(seconds)) }
                .frame(height: 52)
            HStack {
                Text("−\(Int(seconds)) s")
                Spacer()
                Text("\(format(lo)) a \(format(hi))")
                Spacer()
                Text("ahora")
            }
            .font(.text(12))
            .monospacedDigit()
            .foregroundStyle(hit ? c.hitBg : c.ink3)
            .opacity(flat ? 0 : 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(flat ? "Sin señal del sensor"
            : "\(trace.kind == .height ? "Recorrido" : "Ángulo") de los últimos segundos, de \(format(lo)) a \(format(hi)).")
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, lo: Double, hi: Double, seconds: Double) {
        let inset: CGFloat = 3
        let color = hit ? c.hitBg : c.sensor
        let h = size.height - 2 * inset
        func y(_ v: Double) -> CGFloat { inset + CGFloat(1 - (v - lo) / (hi - lo)) * h }

        if flat {
            var line = Path()
            line.move(to: CGPoint(x: 0, y: size.height - inset))
            line.addLine(to: CGPoint(x: size.width, y: size.height - inset))
            ctx.stroke(line, with: .color(hit ? c.hitBg : c.control), lineWidth: 2)
            return
        }
        if let threshold, threshold >= lo, threshold <= hi {
            var line = Path()
            line.move(to: CGPoint(x: 0, y: y(threshold)))
            line.addLine(to: CGPoint(x: size.width, y: y(threshold)))
            ctx.stroke(line, with: .color(hit ? c.hitBg : c.ink2), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        }
        let values = trace.values
        guard values.count > 1 else { return }
        let stride = max(1, values.count / max(1, Int(size.width)))
        let span = max(values.count - 1, Int(seconds * Double(trace.sampleHz)))
        func x(_ i: Int) -> CGFloat { CGFloat(i) / CGFloat(span) * size.width }
        var path = Path()
        var endX: CGFloat = 0
        for i in Swift.stride(from: 0, to: values.count, by: stride) {
            let point = CGPoint(x: x(i), y: y(values[i]))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
            endX = point.x
        }
        var area = path
        area.addLine(to: CGPoint(x: endX, y: size.height))
        area.addLine(to: CGPoint(x: 0, y: size.height))
        area.closeSubpath()
        ctx.fill(area, with: .color(c.lime.opacity(hit ? 0.15 : (c.isDark ? 0.12 : 0.3))))
        ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        if let last = values.last {
            // Where the stack (or the limb) is right now.
            ctx.fill(Path(ellipseIn: CGRect(x: x(values.count - 1) - 4, y: y(last) - 4, width: 8, height: 8)),
                     with: .color(color))
        }
    }
}

/// Whether the exercise counts by height (stack or bar) but the board stays
/// on another profile: firmware older than profile 2 (or 3) ignores the
/// request and keeps counting by tilt, which cannot count a stack or a bar
/// that does not turn. The board reports its profile in every packet; a short
/// grace period covers the command in flight.
private struct FirmwareCheck<Content: View>: View {
    let workout: WorkoutController
    var grace = true
    @ViewBuilder let content: (Bool) -> Content
    @Environment(SensorService.self) private var sensor
    @State private var confirmed = false

    private var mismatch: Bool {
        sensor.connected && workout.followsHeight && !workout.isManual
            && sensor.state.exerciseId != workout.exercise.firmwareProfile
    }

    var body: some View {
        // A stack, so the task runs while there is nothing to show.
        VStack(spacing: 0) { content(confirmed) }
            .task(id: mismatch) {
                guard mismatch else {
                    confirmed = false
                    return
                }
                if grace { try? await Task.sleep(for: .milliseconds(1500)) }
                if !Task.isCancelled && mismatch { confirmed = true }
            }
    }
}

private struct FirmwareNote: View {
    let workout: WorkoutController

    var body: some View {
        NoteBox("Firmware del sensor desactualizado. Este ejercicio cuenta por la altura de la "
            + (workout.exercise.onWeightStack ? "pila de pesas" : "barra")
            + " y el sensor no conoce ese modo: "
            + "sigue contando por inclinación, así que el conteo no es fiable. Carga el firmware "
            + "nuevo en la placa y vuelve a empezar el ejercicio.",
                kind: .warning, icon: .warning)
    }
}

/// The set closed and the board is going over it. Usually under a second.
private struct AnalyzingView: View {
    let workout: WorkoutController
    let onMore: () -> Void
    @Environment(\.colors) private var c

    var body: some View {
        VStack(spacing: 0) {
            WorkoutBar(onMore: onMore)
            VStack(alignment: .leading, spacing: 4) {
                ExerciseTitle(letter: workout.supersetLetter, name: workout.exercise.name)
                Text(setLine(workout.supersetLetter, workout.setNumber, of: workout.totalSets))
                    .font(.text(17))
                    .foregroundStyle(c.ink2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 14)
            BigNumber(text: "\(workout.reps)", maxSize: 360, color: c.ink3)
                .frame(maxHeight: .infinity)
                .padding(.vertical, 16)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(workout.reps) \(plural(workout.reps, "repetición", "repeticiones"))")
            ProgressView()
                .controlSize(.large)
                .tint(c.sensor)
                .frame(height: 48)
            Text("Revisando la serie")
                .font(.text(17, .semibold))
                .foregroundStyle(c.ink)
                .padding(.top, 16)
                .padding(.bottom, 72)
        }
        .padding(.horizontal, kGutter)
    }
}

/// The end-of-set analysis found reps the live count missed. The user
/// confirms them or keeps the live count; nothing is added without asking.
private struct ReviewView: View {
    let workout: WorkoutController
    let onMore: () -> Void
    @Environment(\.colors) private var c

    var body: some View {
        let review = workout.review ?? SetReview(live: workout.reps, found: workout.reps)
        let extra = review.extra
        VStack(spacing: 0) {
            WorkoutBar(onMore: onMore)
                .padding(.horizontal, kGutter)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Revisión de la serie")
                        .font(.text(15, .semibold))
                        .foregroundStyle(c.sensor)
                    // Not drawn, but it says which exercise it is about.
                    Text(setLabel(workout.supersetLetter, workout.setNumber, workout.exercise))
                        .font(.text(15))
                        .foregroundStyle(c.ink2)
                        .padding(.top, 2)
                    Text(extra == 1 ? "Encontramos 1 repetición más" : "Encontramos \(extra) repeticiones más")
                        .font(.text(28, .bold))
                        .foregroundStyle(c.ink)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, 8)
                    Text("Al terminar, el sensor repasó toda la serie y contó repeticiones que el conteo "
                        + "en vivo no registró, por ejemplo alguna lenta o a medio recorrido.")
                        .font(.text(17))
                        .foregroundStyle(c.ink2)
                        .padding(.top, 12)
                    HStack(spacing: 12) {
                        tile("En vivo", review.live, ink: c.ink3, label: c.ink2, background: c.raised)
                        tile("Con la revisión", review.found, ink: c.sensor, label: c.sensor, background: c.sensorTint)
                    }
                    .padding(.top, 24)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EdgeInsets(top: 20, leading: kGutter, bottom: 16, trailing: kGutter))
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BottomAction {
                VStack(spacing: 12) {
                    PrimaryButton(extra == 1 ? "Sumar 1 · quedan \(review.found)" : "Sumar \(extra) · quedan \(review.found)",
                                  height: 64) {
                        workout.resolveReview(addFound: true)
                    }
                    SecondaryButton("Dejar \(review.live)", height: 56) {
                        workout.resolveReview(addFound: false)
                    }
                }
            }
        }
        .onAppear { tick() }
    }

    private func tile(_ title: String, _ reps: Int, ink: Color, label: Color, background: Color) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.text(15, .medium)).foregroundStyle(label)
            BigNumber(text: "\(reps)", maxSize: 110, color: ink)
                .frame(height: 100)
        }
        .padding(.vertical, 20)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .background(background, in: RoundedRectangle(cornerRadius: kRadius))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(reps) \(plural(reps, "repetición", "repeticiones"))")
    }
}

// MARK: - Más

/// "Más": the sensitivity of the exercise and the way out. It reads the
/// workout itself, which goes on behind it.
private struct MoreSheet: View {
    let workout: WorkoutController
    /// True for "Terminar".
    let finish: (Bool?) -> Void
    @Environment(\.colors) private var c

    private var moving: Bool { workout.phase == .transitioning }
    private var exercise: Exercise { moving ? workout.next?.exercise ?? workout.exercise : workout.exercise }
    private var usesSensor: Bool {
        guard workout.phase != .manual else { return false }
        return moving ? !workout.nextIsManual : !workout.isManual
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle("Más", subtitle: exercise.name)
            if usesSensor {
                SensitivityControl(workout: workout)
                    .padding(.top, 16)
                if exercise.followsHeight {
                    Text(heightNote)
                        .font(.text(13))
                        .foregroundStyle(c.ink2)
                        .padding(.top, 12)
                }
            }
            if [.calibrating, .counting, .analyzing].contains(workout.phase) {
                FirmwareCheck(workout: workout, grace: workout.phase == .calibrating) { outdated in
                    if outdated { FirmwareNote(workout: workout).padding(.top, 16) }
                }
            }
            SheetCard {
                ListRow("Terminar…",
                        subtitle: workout.isFree ? "El entrenamiento" : "Este ejercicio o el entrenamiento",
                        icon: .stop, chevron: true, action: { finish(true) })
            }
            .padding(.top, 20)
            PrimaryButton("Listo", height: 56) { finish(nil) }
                .padding(.top, 20)
        }
        .onChange(of: workout.phase) { old, new in
            // Calibrating lasts a second or two: the counter is the same set.
            if !(old == .calibrating && new == .counting) { finish(nil) }
        }
    }

    private var heightNote: String {
        if exercise.onWeightStack { return "Sensor sobre la pila de pesas: cuenta cada subida y bajada completa." }
        if exercise.firmwareProfile == kBarFromTopProfile {
            return "Sensor sobre la barra: cuenta cada bajada y subida; la repetición suma al terminar de subir."
        }
        return "Sensor sobre la barra: cuenta cada subida y bajada completa."
    }
}

/// How strict the counter is, like a volume slider: drag towards "Flexible"
/// and short or incomplete reps count too, towards "Estricto" only full
/// ones. It reaches the board right away, mid-set too, and is kept per
/// exercise.
private struct SensitivityControl: View {
    let workout: WorkoutController
    @Environment(\.colors) private var c

    private func hint(_ v: Int) -> String {
        switch v {
        case ..<25: "Solo cuenta repeticiones completas"
        case ..<45: "Pide repeticiones casi completas"
        case ...55: "Normal"
        case ...75: "También cuenta repeticiones algo cortas"
        default: "Cuenta repeticiones cortas o incompletas"
        }
    }

    var body: some View {
        let v = workout.sensitivity
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Sensibilidad").font(.text(15, .semibold)).foregroundStyle(c.ink)
                Spacer(minLength: 0)
                Text(hint(v))
                    .font(.text(13))
                    .foregroundStyle(c.ink2)
                    .multilineTextAlignment(.trailing)
            }
            SensitivitySlider(value: v, onChange: workout.setSensitivity)
            HStack {
                Text("Estricto")
                Spacer()
                Text("Flexible")
            }
            .font(.text(13))
            .foregroundStyle(c.ink2)
            .accessibilityHidden(true)
        }
    }
}

/// Track, sensor fill and a knob, in steps of 5.
private struct SensitivitySlider: View {
    let value: Int
    let onChange: (Int) -> Void
    @Environment(\.colors) private var c
    /// The drag in progress, told apart by where it started: a scroll can take
    /// it over without an end.
    @State private var drag: (start: CGPoint, horizontal: Bool)?

    var body: some View {
        GeometryReader { geo in
            let knob: CGFloat = 28
            let width = max(1, geo.size.width - knob)
            let x = CGFloat(value) / 100 * width
            ZStack(alignment: .leading) {
                Capsule().fill(c.control).frame(height: 6)
                Capsule().fill(c.sensor).frame(width: x + knob / 2, height: 6)
                Circle()
                    .fill(c.ink)
                    .frame(width: knob, height: knob)
                    .offset(x: x)
            }
            .frame(height: 44)
            .contentShape(Rectangle())
            // On the rest screen it sits inside a scroll view: a drag that
            // starts vertical is a scroll.
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { g in
                        if drag?.start != g.startLocation {
                            drag = (g.startLocation, abs(g.translation.width) > abs(g.translation.height))
                        }
                        if drag?.horizontal == true { set(g.location.x, knob, width) }
                    }
                    .onEnded { _ in drag = nil }
            )
            .simultaneousGesture(SpatialTapGesture().onEnded { set($0.location.x, knob, width) })
        }
        .frame(height: 44)
        .accessibilityElement()
        .accessibilityLabel("Sensibilidad del contador")
        .accessibilityValue("\(value) %")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onChange(min(100, value + 10))
            case .decrement: onChange(max(0, value - 10))
            @unknown default: break
            }
        }
    }

    private func set(_ location: CGFloat, _ knob: CGFloat, _ width: CGFloat) {
        let raw = (location - knob / 2) / width * 100
        onChange(Int((min(100, max(0, raw)) / 5).rounded()) * 5)
    }
}

// MARK: - Rest

/// One set of the round just done.
private struct RoundTab: Hashable {
    let id: Int
    let title: String

    init(_ entry: Correctable) {
        id = entry.id
        title = setLabel(entry.letter, entry.round, entry.exercise)
    }
}

private struct RestView: View {
    let workout: WorkoutController
    let onMore: () -> Void
    let onChangeExercise: () -> Void
    let onEnd: () -> Void
    @Environment(WorkoutCenter.self) private var center
    @Environment(\.colors) private var c
    /// Record picked with the A/B switch; nil means the last one.
    @State private var pickedRecord: Int?

    var body: some View {
        // After a superset round both sets can be corrected.
        let round = workout.isFree ? [] : workout.correctable
        let picked = round.first { $0.id == pickedRecord } ?? round.last
        let onLast = picked == nil || picked?.id == round.last?.id
        let hasTabs = round.count > 1
        let last = picked?.record ?? workout.lastRecord
        let note = onLast ? workout.analysisNote?.message : nil
        // It belongs to the exercise of the last set, counted by the sensor.
        // In a superset it is in "Más".
        let showsSensitivity = onLast && !hasTabs && picked?.letter == nil && !workout.isManual
            && (picked.map { $0.exercise.id == workout.exercise.id } ?? true)

        VStack(spacing: 0) {
            WorkoutBar(title: "Descanso", onMore: onMore)
                .padding(.horizontal, kGutter)
            // As drawn when it all fits; otherwise "Sigue" goes before what
            // can wait, and it scrolls.
            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    clock(height: 112)
                    done(last, picked: picked, round: round, showsTrace: !hasTabs, note: note)
                    if showsSensitivity { sensitivity }
                    upNext
                }
                .padding(EdgeInsets(top: 8, leading: kGutter, bottom: 8, trailing: kGutter))
                .frame(maxHeight: .infinity, alignment: .top)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        clock(height: 84)
                        done(last, picked: picked, round: round, showsTrace: false, note: note)
                        upNext
                        if showsSensitivity { sensitivity }
                        if !hasTabs, let trace = last?.trace {
                            TraceChart(trace: trace, height: 44).card()
                        }
                    }
                    .padding(EdgeInsets(top: 8, leading: kGutter, bottom: 16, trailing: kGutter))
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { actions }
    }

    private func clock(height: CGFloat) -> some View {
        let total = workout.restTotal
        let time = formatClock(total == nil ? workout.restElapsed : workout.restRemaining)
        return VStack(spacing: 0) {
            BigNumber(text: time, maxSize: 160, color: c.ink)
                .frame(height: height)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(total == nil ? "Tiempo de descanso: \(time)" : "Quedan \(time) de descanso")
                .accessibilityAddTraits(.updatesFrequently)
            if let total {
                VStack(spacing: 6) {
                    ProgressTrack(value: Double(workout.restElapsed) / Double(max(1, total)), height: 6)
                    HStack {
                        Text(formatClock(min(total, max(0, workout.restElapsed))))
                        Spacer()
                        Text(formatClock(total))
                    }
                    .font(.text(13))
                    .monospacedDigit()
                    .foregroundStyle(c.ink2)
                }
                .padding(.top, 10)
                .accessibilityHidden(true)
            } else {
                Text("Tiempo de descanso")
                    .font(.text(15, .medium))
                    .foregroundStyle(c.ink2)
                    .padding(.top, 8)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 20)
    }

    /// The set just done, or the two of a superset round.
    @ViewBuilder
    private func done(_ last: SetRecord?, picked: Correctable?, round: [Correctable], showsTrace: Bool,
                      note: String?) -> some View {
        if round.count > 1, let picked {
            let tabs = round.map(RoundTab.init)
            TabSwitch(tabs: tabs, selected: RoundTab(picked), label: \.title) { pickedRecord = $0.id }
                .accessibilityHint("Muestra esta serie para corregirla")
        } else if workout.isFree, let last {
            Text("\(workout.exercise.name) · serie \(last.setNumber)")
                .font(.text(15, .medium))
                .foregroundStyle(c.ink2)
                .frame(maxWidth: .infinity)
        }
        setCard(last, picked: picked, showsTrace: showsTrace)
        if let note {
            Text(note)
                .font(.text(13))
                .foregroundStyle(c.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
        }
    }

    private var sensitivity: some View {
        HStack(spacing: 16) {
            Text("Sensibilidad").font(.text(15, .semibold)).foregroundStyle(c.ink)
            SensitivitySlider(value: workout.sensitivity, onChange: workout.setSensitivity)
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private var upNext: some View {
        if !workout.isFree, let next = workout.next { nextCard(next) }
    }

    private func setCard(_ last: SetRecord?, picked: Correctable?, showsTrace: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(last?.targetReps.map { "\(last?.reps ?? 0) / \($0)" } ?? "\(last?.reps ?? 0)")
                    .font(.number(32))
                    .foregroundStyle(c.ink)
                    .accessibilityLabel(last?.targetReps.map { "\(last?.reps ?? 0) de \($0) repeticiones" }
                        ?? "\(last?.reps ?? 0) repeticiones")
                Text(last?.targetReps == nil ? "reps · \(velocity(last))" : velocity(last))
                    .font(.text(15, .medium))
                    .foregroundStyle(c.ink2)
                    .accessibilityLabel(last?.meanVelocity == nil ? "Sin velocidad media"
                        : "Velocidad media \(velocity(last))")
                Spacer(minLength: 0)
                // The sensor can miss a rep, and a set that came up short
                // should be recorded as it was.
                if let last {
                    TextAction(label: "Corregir", colorKey: \.ink, weight: .semibold, size: 15) {
                        correct(last, picked: picked)
                    }
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(minHeight: 56)
            Rectangle().fill(c.line).frame(height: 0.5)
            HStack(spacing: 8) {
                Text("Peso usado")
                    .font(.text(17))
                    .foregroundStyle(c.ink2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                WeightStepper(valueKg: last?.weightKg, large: false, compact: true) { kg in
                    if let picked {
                        workout.setWeight(kg, record: picked.id)
                    } else {
                        workout.setLastWeight(kg)
                    }
                }
            }
            .frame(minHeight: 60)
            if showsTrace, let trace = last?.trace {
                // The set just done, one wave per rep.
                TraceChart(trace: trace, height: 36)
                    .padding(.bottom, 10)
            }
        }
        .padding(.horizontal, 16)
        .container()
    }

    private func velocity(_ last: SetRecord?) -> String {
        last?.meanVelocity.map { "\(formatVelocity($0)) m/s" } ?? "— m/s"
    }

    private func correct(_ last: SetRecord, picked: Correctable?) {
        if let picked { return correctReps(picked, workout: workout) }
        Task {
            if let reps = await askReps(title: "\(workout.exercise.name) · serie \(last.setNumber)",
                                        initial: last.reps, target: last.targetReps) {
                workout.setLastReps(reps)
            }
        }
    }

    private func moveLine(_ exercise: Exercise) -> String {
        let note = exercise.placementNote
        guard let first = note.first else { return "Mueve el sensor para la siguiente serie." }
        return "Mueve el sensor: \(first.lowercased())\(note.dropFirst())"
    }

    private func nextCard(_ next: PlannedSet) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Sigue")
            VStack(alignment: .leading, spacing: 6) {
                ExerciseTitle(letter: next.letter, name: next.exercise.name, size: 17)
                Text(setLine(next.letter, next.setNumber, of: next.totalSets ?? 0) + " · "
                    + targetLine(next.targetReps, next.weightKg))
                    .font(.text(13))
                    .foregroundStyle(c.ink2)
                if next.needsReady {
                    let manual = workout.nextIsManual
                    HStack(spacing: 8) {
                        if !manual { AppIcon(.sensor, size: 20, color: c.sensor).accessibilityHidden(true) }
                        Text(manual ? "La siguiente serie va sin sensor." : moveLine(next.exercise))
                            .font(.text(13, .semibold))
                            .foregroundStyle(manual ? c.ink2 : c.sensor)
                    }
                }
                if workout.swappableItem != nil {
                    TextAction(label: "Cambiar por alternativa", colorKey: \.ink, weight: .semibold, size: 15) {
                        Task { await swapAlternative(workout) }
                    }
                    .padding(.bottom, -12)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
        }
    }

    private var actions: some View {
        BottomAction {
            VStack(spacing: 8) {
                if workout.isFree {
                    PrimaryButton("Siguiente serie", height: 64, action: workout.startNextSet)
                    SecondaryButton("Cambiar ejercicio", height: 56, action: onChangeExercise)
                    TextAction(label: "Terminar entrenamiento", action: onEnd)
                } else if workout.waitingForSensor {
                    // The rest is over, but the sensor is counting someone
                    // else's set: it is not taken without asking.
                    Text(sensorBusyText(center, action: "empezar"))
                        .font(.text(13))
                        .foregroundStyle(c.ink2)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    PrimaryButton("Empezar serie", height: 64, action: workout.startNextSet)
                } else if let next = workout.next {
                    if !next.needsReady {
                        Text("Empieza sola al terminar el descanso.")
                            .font(.text(13))
                            .foregroundStyle(c.ink2)
                    }
                    PrimaryButton("Empezar ya", height: 64, action: workout.startNextSet)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Supersets

/// "Corregir" for one set of the round, by its record index: the rest can end
/// while the sheet is open.
@MainActor
private func correctReps(_ entry: Correctable, workout: WorkoutController) {
    let title = entry.letter == nil
        ? "\(entry.exercise.name) · serie \(entry.record.setNumber)"
        : setLabel(entry.letter, entry.round, entry.exercise)
    Task {
        if let reps = await askReps(title: title, initial: entry.record.reps, target: entry.record.targetReps) {
            workout.setReps(reps, record: entry.id)
        }
    }
}

/// Moving the sensor to the other exercise of the superset. Nothing starts
/// until the user says the sensor is in place.
private struct TransitionView: View {
    let workout: WorkoutController
    let onMore: () -> Void
    let onEnd: () -> Void
    @Environment(\.colors) private var c
    /// The set whose reps and weight are open for correction.
    @State private var correcting: Int?

    private var manual: Bool { workout.nextIsManual }

    var body: some View {
        VStack(spacing: 0) {
            WorkoutBar(title: "Cambio", onMore: onMore)
                .padding(.horizontal, kGutter)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    let done = workout.correctable
                    if !done.isEmpty {
                        ListCard {
                            ForEach(done) { entry in
                                if entry.id != done.first?.id { RowDivider() }
                                doneRow(entry)
                            }
                        }
                    }
                    if let note = workout.analysisNote {
                        Text(note.message)
                            .font(.text(13))
                            .foregroundStyle(c.ink2)
                            .padding(.horizontal, 16)
                            .padding(.top, 10)
                    }
                    if let next = workout.next { nextBlock(next) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EdgeInsets(top: 16, leading: kGutter, bottom: 16, trailing: kGutter))
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BottomAction {
                PrimaryButton(manual ? "Empezar" : "Sensor listo", height: 72, action: workout.readyForNext)
            }
        }
        .onAppear { tick() }
    }

    private func doneRow(_ entry: Correctable) -> some View {
        let label = setLabel(entry.letter, entry.round, entry.exercise)
        let open = correcting == entry.id
        let reps = entry.record.targetReps.map { "\(entry.record.reps) / \($0) repeticiones" }
            ?? "\(entry.record.reps) repeticiones"
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 12) {
                    if let letter = entry.letter { LetterBadge(letter) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.exercise.name)
                            .font(.text(15, .semibold))
                            .foregroundStyle(c.ink)
                            .lineLimit(2)
                        Text("\(reps) · \(weightText(entry.record.weightKg))")
                            .font(.text(13))
                            .foregroundStyle(c.ink2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(label). \(reps), \(weightText(entry.record.weightKg))")
                TextAction(label: open ? "Listo" : "Corregir", colorKey: \.ink, weight: .semibold, size: 15) {
                    correcting = open ? nil : entry.id
                }
                .accessibilityLabel(open ? "Cerrar corrección de \(label)" : "Corregir \(label)")
            }
            .frame(minHeight: 64)
            if open {
                HStack {
                    Text("Repeticiones").font(.text(15)).foregroundStyle(c.ink2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    CountStepper(value: entry.record.reps, compact: true) { workout.setReps($0, record: entry.id) }
                }
                .padding(.vertical, 8)
                HStack {
                    Text("Peso usado").font(.text(15)).foregroundStyle(c.ink2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    WeightStepper(valueKg: entry.record.weightKg, large: false, compact: true) {
                        workout.setWeight($0, record: entry.id)
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 14)
            }
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private func nextBlock(_ next: PlannedSet) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            // Only right after A: B after a rest, or after a skip, is not.
            Text(next.letter == "B" && workout.correctable.last?.letter == "A"
                && workout.correctable.last?.round == next.setNumber ? "Sigue · sin descanso" : "Sigue")
                .font(.text(15, .semibold))
                .foregroundStyle(c.ink2)
            ExerciseTitle(letter: next.letter, name: next.exercise.name, size: 28, weight: .bold)
            Text(setLine(next.letter, next.setNumber, of: next.totalSets) + " · "
                + targetLine(next.targetReps, next.weightKg))
                .font(.text(17))
                .foregroundStyle(c.ink2)
        }
        .padding(.top, 24)
        if !manual {
            HStack(spacing: 20) {
                AppIcon(next.exercise.placement.icon, size: 56, color: c.sensor, strokeWidth: 0.7)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Coloca el sensor")
                        .font(.text(17, .semibold))
                        .foregroundStyle(c.sensor)
                    Text(next.exercise.placementNote)
                        .font(.text(17))
                        .foregroundStyle(c.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(EdgeInsets(top: 20, leading: 18, bottom: 20, trailing: 16))
            .background(c.sensorTint, in: RoundedRectangle(cornerRadius: kRadius))
            .padding(.top, 16)
            .accessibilityElement(children: .combine)
            if let load = next.exercise.load {
                LoadSwitch(workout: workout, load: load)
                    .padding(.top, 14)
            }
        }
        ListCard {
            if workout.swappableItem != nil {
                ListRow("Cambiar por alternativa", icon: .swap, chevron: true,
                        action: { Task { await swapAlternative(workout) } })
                RowDivider(inset: 52)
            }
            ListRow("Registrar sin sensor", icon: .edit, action: toggleManual) {
                // The whole row is the target.
                AppSwitch(value: manual) { _ in }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .accessibilityValue(manual ? "Activado" : "Desactivado")
            .accessibilityAddTraits(.isToggle)
            RowDivider(inset: 52)
            ListRow("No puedo hacerlo ahora", icon: .stop, chevron: true, action: cannotDoNow)
        }
        .padding(.top, 20)
        TextAction(label: "Terminar", weight: .medium, size: 15, action: onEnd)
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
    }

    private func toggleManual() {
        tick()
        workout.setManual(!manual)
    }

    /// A dialog may outlive the set it was about.
    private func isStillNext(_ planned: PlannedSet) -> Bool {
        workout.phase == .transitioning && workout.next?.itemIndex == planned.itemIndex
            && workout.next?.setNumber == planned.setNumber
    }

    private func cannotDoNow() {
        guard let next = workout.next else { return }
        let name = next.letter.map { "\($0)\(next.setNumber)" } ?? next.exercise.name
        Task {
            let choice: CannotDoChoice? = await OverlayCenter.shared.sheet { finish in
                AnyView(CannotDoSheet(workout: workout, name: name, finish: finish))
            }
            guard let choice, isStillNext(next) else { return }
            switch choice {
            case .alternative:
                await swapAlternative(workout)
            case .skip:
                let skip = await confirm(title: "¿Saltar \(name)?", message: "No se guarda esta serie.",
                                         confirmLabel: "Saltar")
                if skip && isStillNext(next) { workout.skipNext() }
            case .split:
                if workout.canSplit { workout.splitSuperset() }
            }
        }
    }
}

private enum CannotDoChoice { case alternative, skip, split }

private enum FinishChoice {
    case exercise(Int)
    case workout
}

/// "Terminar": which exercise, or the whole workout. The set may close while
/// it is open: the rows stay as they were, so none moves under the finger,
/// and the controller ignores an exercise already ended.
private struct FinishSheet: View {
    let workout: WorkoutController
    let options: [Finishable]
    let finish: (FinishChoice?) -> Void
    @Environment(\.colors) private var c

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle("¿Qué quieres terminar?")
            SheetCard {
                ForEach(options) { option in
                    row(option)
                    RowDivider(inset: 52)
                }
                ListRow("Terminar entrenamiento", subtitle: "Se guardan las series que ya hiciste.",
                        icon: .stop, action: { finish(.workout) })
            }
            .padding(.top, 16)
            if !options.isEmpty {
                Text("Si terminas un ejercicio, sigue el resto de la rutina.")
                    .font(.text(13))
                    .foregroundStyle(c.ink2)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
            }
            SecondaryButton("Cancelar", height: 56) { finish(nil) }
                .padding(.top, 20)
        }
        .onChange(of: workout.phase) { _, phase in
            if phase == .finished { finish(nil) }
        }
    }

    /// Like a ListRow, with the superset letter instead of the icon.
    private func row(_ option: Finishable) -> some View {
        Pressable(action: { finish(.exercise(option.id)) },
                  label: "Terminar \(option.letter.map { "\($0), " } ?? "")\(option.exercise.name). "
                    + "No se hacen las series que faltan.") {
            HStack(spacing: 12) {
                if let letter = option.letter {
                    LetterBadge(letter)
                } else {
                    AppIcon(option.exercise.equipment.icon, size: 24, color: c.ink)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Terminar \(option.exercise.name)")
                        .font(.text(17))
                        .foregroundStyle(c.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text("No se hacen las series que faltan.")
                        .font(.text(13))
                        .foregroundStyle(c.ink2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 72)
        }
    }
}

private struct CannotDoSheet: View {
    let workout: WorkoutController
    let name: String
    let finish: (CannotDoChoice?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle("No puedo hacerlo ahora")
            SheetCard {
                if workout.swappableItem != nil {
                    ListRow("Cambiar por alternativa", subtitle: "Mismas series y repeticiones.",
                            icon: .swap, chevron: true, action: { finish(.alternative) })
                    RowDivider(inset: 52)
                }
                ListRow("Saltar \(name)", subtitle: "No se guarda esta serie.",
                        icon: .skip, chevron: true, action: { finish(.skip) })
                if workout.canSplit {
                    RowDivider(inset: 52)
                    ListRow("Separar biserie", subtitle: "Solo por hoy: cada ejercicio sigue por su cuenta.",
                            icon: .link, chevron: true, action: { finish(.split) })
                }
            }
            .padding(.top, 16)
            SecondaryButton("Cancelar", height: 56) { finish(nil) }
                .padding(.top, 20)
        }
        .onChange(of: workout.phase) { _, _ in finish(nil) }
    }
}

/// A set of an exercise done without the sensor: the user says how many.
private struct ManualSetView: View {
    let workout: WorkoutController
    let onMore: () -> Void
    let onEnd: () -> Void
    @Environment(\.colors) private var c
    @State private var reps: Int?
    /// Outer nil: untouched, the planned weight stays.
    @State private var weight: Double??

    private static let maxReps = 999

    /// What the sensor counted before it was lost, or else the target.
    private var startReps: Int { workout.manualStart ?? workout.targetReps ?? 0 }

    var body: some View {
        let current = reps ?? startReps
        let kg: Double? = weight ?? workout.weightKg
        VStack(spacing: 0) {
            WorkoutBar(title: "Sin sensor", showsSensor: false, onMore: onMore)
                .padding(.horizontal, kGutter)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ExerciseTitle(letter: workout.supersetLetter, name: workout.exercise.name)
                    Text(setLine(workout.supersetLetter, workout.setNumber, of: workout.totalSets ?? 0)
                        + " · objetivo \(workout.targetReps ?? 0)")
                        .font(.text(17))
                        .foregroundStyle(c.ink2)
                        .padding(.top, 6)
                    Text("Repeticiones")
                        .font(.text(15, .medium))
                        .foregroundStyle(c.ink2)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 32)
                    HStack(spacing: 8) {
                        stepButton(.minus, "Quitar una repetición", current > 0 ? { reps = current - 1 } : nil)
                        Pressable(action: typeReps, label: "\(current) repeticiones. Toca para escribirlas.") {
                            BigNumber(text: "\(current)", maxSize: 180, color: c.ink)
                                .frame(maxWidth: .infinity)
                                .frame(height: 148)
                        }
                        stepButton(.plus, "Sumar una repetición",
                                   current < Self.maxReps ? { reps = current + 1 } : nil)
                    }
                    .padding(.top, 8)
                    if let counted = workout.manualStart {
                        Text("El sensor contó \(counted) antes de desconectarse. Suma las que falten.")
                            .font(.text(13))
                            .foregroundStyle(c.ink2)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 4)
                    }
                    HStack(spacing: 8) {
                        Text("Peso usado")
                            .font(.text(17))
                            .foregroundStyle(c.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        WeightStepper(valueKg: kg, large: false, compact: true) { weight = .some($0) }
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 72)
                    .container()
                    .padding(.top, 28)
                    ListCard {
                        ListRow("Usar el sensor", icon: .sensor, chevron: true, action: {
                            if let weight { workout.setPlannedWeight(weight) }
                            workout.setManual(false)
                        })
                    }
                    .padding(.top, 20)
                    TextAction(label: "Terminar", weight: .medium, size: 15, action: onEnd)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EdgeInsets(top: 20, leading: kGutter, bottom: 16, trailing: kGutter))
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BottomAction { PrimaryButton("Guardar serie", height: 72, action: save) }
        }
    }

    private func save() {
        guard workout.phase == .manual else { return }
        let index = workout.records.count
        workout.finishManualSet(reps: reps ?? startReps)
        // The set is stored with the planned weight; correct it if changed.
        if let weight, workout.records.indices.contains(index), workout.records[index].weightKg != weight {
            workout.setWeight(weight, record: index)
        }
    }

    private func typeReps() {
        Task {
            if let n = await askCount(title: "Repeticiones", initial: reps ?? startReps,
                                      min: 0, max: Self.maxReps) {
                reps = n
            }
        }
    }

    private func stepButton(_ icon: AppIconKind, _ label: String, _ action: (() -> Void)?) -> some View {
        Pressable(action: action.map { step in { tick(); step() } }, label: label) {
            AppIcon(icon, size: 28, color: c.ink)
                .frame(width: 72, height: 72)
                .background(c.fill, in: Circle())
                .opacity(action == nil ? 0.4 : 1)
        }
    }
}

// MARK: - Alternatives

/// "Cambiar por alternativa": in a routine, do one of the item's
/// alternatives instead (the machine is taken, say). Offered while
/// calibrating and, for the coming exercise, during the rest and the change.
@MainActor
private func swapAlternative(_ workout: WorkoutController) async {
    guard let target = workout.swappableItem else { return }
    let picked: Exercise? = await OverlayCenter.shared.sheet { finish in
        AnyView(AlternativeSheet(workout: workout, item: target.index, finish: finish))
    }
    if let picked { workout.chooseAlternative(picked, forItem: target.index) }
}

/// The main exercise of a routine item and its alternatives. It closes once
/// the exercise can no longer be changed.
private struct AlternativeSheet: View {
    let workout: WorkoutController
    let item: Int
    let finish: (Exercise?) -> Void
    @Environment(\.colors) private var c

    private var target: (index: Int, options: [Exercise], currentId: String)? {
        workout.swappableItem.flatMap { $0.index == item ? $0 : nil }
    }

    var body: some View {
        let options = target?.options ?? []
        let currentId = target?.currentId
        let mainId = workout.routine.flatMap { $0.items.indices.contains(item) ? $0.items[item].exerciseId : nil }
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle("¿Qué vas a hacer?",
                       subtitle: "Mismas series y repeticiones. El peso es el último que usaste con ese ejercicio.")
            HeightCap(height: 420) {
                ViewThatFits(in: .vertical) {
                    list(options, currentId, mainId)
                    ScrollView { list(options, currentId, mainId) }
                }
            }
            .padding(.top, 16)
            SecondaryButton("Cancelar", height: 56) { finish(nil) }
                .padding(.top, 20)
        }
        .onChange(of: target == nil) { _, gone in
            if gone { finish(nil) }
        }
    }

    private func list(_ options: [Exercise], _ currentId: String?, _ mainId: String?) -> some View {
        SheetCard {
            ForEach(options) { option in
                let selected = option.id == currentId
                if option.id != options.first?.id { RowDivider(inset: 52) }
                ListRow(option.name,
                        subtitle: option.id == mainId ? "Principal · \(option.equipment.label)" : option.equipment.label,
                        icon: option.equipment.icon, semibold: selected, action: { finish(option) }) {
                    if selected { AppIcon(.check, size: 22, color: c.ink).accessibilityHidden(true) }
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}
