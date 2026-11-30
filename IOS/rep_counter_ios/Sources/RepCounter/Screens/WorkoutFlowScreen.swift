import SwiftUI

/// Makes sure the sensor is connected, then opens the workout.
@MainActor
func startWorkout(_ spec: WorkoutSpec, sensor: SensorService) {
    if sensor.connected {
        Router.shared.push(.workout(spec))
    } else {
        Router.shared.push(.connection(then: spec))
    }
}

/// Starts a routine, asking first which alternatives to do today if it has any.
@MainActor
func startRoutine(_ routine: Routine, repo: GymRepository, sensor: SensorService) {
    let items = routine.items
    // As in the workout: items the catalog lacks are not done.
    let rows = items.indices.compactMap { i -> StartRow? in
        guard repo.exercise(items[i].exerciseId) != nil else { return nil }
        let options = items[i].optionIds.compactMap(repo.exercise)
        return options.count > 1 ? StartRow(id: i, options: options, partner: items.partner(of: i)) : nil
    }
    var spec = WorkoutSpec(kind: .routine(routine))
    guard !rows.isEmpty else { return startWorkout(spec, sensor: sensor) }
    Task {
        let choices: [Int: String]? = await OverlayCenter.shared.sheet { finish in
            AnyView(StartSheet(items: items, rows: rows, finish: finish))
        }
        guard let choices else { return }
        spec.choices = choices
        startWorkout(spec, sensor: sensor)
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
            Text("¿Qué vas a hacer hoy?")
                .font(.text(22, .semibold))
                .foregroundStyle(c.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer().frame(height: 4)
            Text("Mismas series y repeticiones. Puedes cambiarlo después, antes de cada ejercicio.")
                .font(.text(16))
                .foregroundStyle(c.ink2)
            ViewThatFits(in: .vertical) {
                list
                ScrollView { list }
            }
            .frame(maxHeight: 420)
            PrimaryButton("Empezar") { finish(choices) }
                .padding(.top, 20)
        }
    }

    private var list: some View {
        // Numbered as in the routine: "1A" and "1B" in a superset.
        let positions = routinePositions(items)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                AppLabel("Ejercicio \(positions[row.id].number)\(positions[row.id].letter ?? "")").padding(.top, 20)
                // Not the one its superset partner is doing.
                ForEach(row.options.filter { $0.id == current(row.id) || $0.id != row.partner.map(current) }) {
                    optionRow($0, in: row)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func optionRow(_ option: Exercise, in row: StartRow) -> some View {
        let selected = option.id == current(row.id)
        return Pressable(action: { tick(); choices[row.id] = option.id }, label: option.name) {
            HStack(spacing: 12) {
                AppIcon(option.equipment.icon, size: 22, color: c.ink2)
                Text(option.name)
                    .font(.text(17, selected ? .semibold : .medium))
                    .foregroundStyle(c.ink)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if selected { AppIcon(.check, size: 22, color: c.mark) }
            }
            .frame(minHeight: 56)
            .bottomRule(c.line)
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Calibración → Contador → Descanso → … → Resumen, driven by the
/// controller's phase.
struct WorkoutFlowScreen: View {
    let spec: WorkoutSpec
    let route: Route

    @Environment(GymRepository.self) private var repo
    @Environment(SensorService.self) private var sensor
    @Environment(SettingsController.self) private var settings
    @Environment(\.colors) private var c
    @State private var workout: WorkoutController?
    @State private var closing = false

    private func close() {
        guard let workout, !closing else { return }
        closing = true
        let session = workout.finish()
        workout.dispose()
        Router.shared.blocked.remove(route)
        guard let session else {
            Router.shared.pop()
            return
        }
        tick()
        Router.shared.replaceTop(with: .summary(session, justFinished: true))
    }

    private func askToEnd() {
        guard let workout else { return }
        // While calibrating the board may still report an old count.
        let hasSets = !workout.records.isEmpty
            || ([.counting, .analyzing, .reviewing].contains(workout.phase) && workout.reps > 0)
        Task {
            let end = await confirm(
                title: "¿Terminar entrenamiento?",
                message: hasSets
                    ? "Se guardan las series que ya hiciste."
                    : "Todavía no hay series; no se guardará nada.",
                confirmLabel: "Terminar",
                cancelLabel: "Seguir"
            )
            if end && !closing { close() }
        }
    }

    /// "Terminar": the exercise or the whole workout.
    private func askToFinish() {
        guard let workout else { return }
        guard !workout.isFree else { return askToEnd() }
        let options = workout.finishable
        Task {
            let choice: FinishChoice? = await OverlayCenter.shared.sheet { finish in
                AnyView(FinishSheet(options: options, finish: finish))
            }
            switch choice {
            case .exercise(let item): workout.finishExercise(item)
            case .workout: askToEnd()
            case nil: break
            }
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
                let hit = workout.phase == .counting && workout.targetReached
                Group {
                    switch workout.phase {
                    case .calibrating: CalibrationView(workout: workout, onEnd: askToFinish)
                    case .counting: CounterView(workout: workout, onEnd: askToFinish)
                    case .analyzing: AnalyzingView(workout: workout)
                    case .reviewing: ReviewView(workout: workout)
                    case .resting: RestView(workout: workout, onChangeExercise: pickExercise, onEnd: askToFinish)
                    case .transitioning: TransitionView(workout: workout, onEnd: askToFinish)
                    case .manual:
                        ManualSetView(workout: workout, onEnd: askToFinish)
                            .id(workout.records.count)
                    case .finished: Color.clear
                    }
                }
                .background((hit ? c.hitBg : c.bg).ignoresSafeArea().animation(.linear(duration: 0.2), value: hit))
                .onChange(of: workout.phase, initial: true) { _, phase in
                    if phase == .finished && !closing { close() }
                }
            } else {
                Color.clear
            }
        }
        .blocksBack(route, true)
        .onAppear {
            guard workout == nil else { return }
            let controller: WorkoutController
            switch spec.kind {
            case .routine(let routine):
                controller = WorkoutController(routine: routine, choices: spec.choices, repository: repo, sensor: sensor,
                                               settings: settings)
            case .free(let exercise, let weightKg):
                controller = WorkoutController(freeExercise: exercise, weightKg: weightKg,
                                               repository: repo, sensor: sensor, settings: settings)
            }
            workout = controller
            controller.start()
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
            // Only when the workout leaves the stack, not when the picker or
            // the connection screen covers it.
            if !Router.shared.path.contains(route) {
                workout?.dispose()
                Router.shared.blocked.remove(route)
            }
        }
    }
}

/// "A1 · Press de banca" in a superset, the plain name otherwise.
private func setLabel(_ letter: String?, _ round: Int, _ exercise: Exercise) -> String {
    letter.map { "\($0)\(round) · \(exercise.name)" } ?? exercise.name
}

/// "8 repeticiones · 60 kg".
private func targetLine(_ reps: Int?, _ kg: Double?) -> String {
    "\(reps ?? 0) repeticiones · " + (kg.map { "\(formatKg($0)) kg" } ?? "peso corporal")
}

/// Stack or plates: the gym's machine may not be loaded as the catalog says,
/// and the counting profile depends on it.
private struct LoadChips: View {
    let workout: WorkoutController
    let load: MachineLoad

    var body: some View {
        HStack(spacing: 8) {
            ForEach(MachineLoad.allCases, id: \.self) { option in
                FillChip(label: option.label, selected: option == load, fontSize: 14) {
                    if option != load { tick(); workout.setLoad(option) }
                }
            }
            Spacer(minLength: 0)
        }
    }
}

private struct CalibrationView: View {
    let workout: WorkoutController
    let onEnd: () -> Void
    @Environment(SensorService.self) private var sensor
    @Environment(\.colors) private var c

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(setLabel(workout.supersetLetter, workout.setNumber, workout.exercise))
                    .font(.text(16))
                    .foregroundStyle(c.ink2)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                SensorBadge()
            }
            .frame(height: 48)
            if !workout.isFree {
                FlowLayout(spacing: 20, runSpacing: 0) {
                    if workout.swappableItem != nil { SwapAlternativeAction(workout: workout) }
                    TextAction(label: "Registrar sin sensor", colorKey: \.ink, size: 14, underline: true) {
                        workout.setManual(true)
                    }
                }
            }
            if let load = workout.exercise.load {
                LoadChips(workout: workout, load: load)
                    .padding(.top, 8)
            }
            FirmwareCheckBanner(workout: workout)
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                Text("Quédate quieto en posición de inicio")
                    .font(.text(44))
                    .foregroundStyle(c.ink)
                    .multilineTextAlignment(.center)
                Spacer().frame(height: 48)
                if sensor.connected {
                    // The board does not report progress; this fills over the
                    // usual time and waits near the end for its confirmation.
                    CalibrationTrack().id(workout.exercise.id)
                    Spacer().frame(height: 12)
                    AppLabel("Calibrando sensor", alignment: .center)
                } else {
                    Text("El sensor está desconectado.")
                        .font(.text(18))
                        .foregroundStyle(c.ink2)
                        .multilineTextAlignment(.center)
                    Spacer().frame(height: 20)
                    SecondaryButton("Conectar sensor") { Router.shared.push(.connection(then: nil)) }
                }
                Spacer(minLength: 0)
            }
            if !workout.isFree {
                TextAction(label: workout.isFree ? "Terminar entrenamiento" : "Terminar", action: onEnd)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(EdgeInsets(top: 0, leading: kGutter, bottom: workout.isFree ? 40 : 24, trailing: kGutter))
    }
}

private struct CalibrationTrack: View {
    @Environment(\.colors) private var c
    @State private var value = 0.0

    var body: some View {
        ProgressTrack(value: value, fill: c.mark)
            .onAppear {
                withAnimation(.linear(duration: 1.5)) { value = 0.9 }
            }
    }
}

private struct CounterView: View {
    let workout: WorkoutController
    let onEnd: () -> Void
    @Environment(SensorService.self) private var sensor
    @Environment(\.colors) private var c
    @State private var lastAngle = 0.0
    @State private var rising = true

    var body: some View {
        let angle = min(90, max(0, sensor.state.angleDegrees))
        let threshold = Double(workout.exercise.thresholdDegrees)
        let hit = workout.targetReached
        // Profiles 2 and 3: the sensor rides a weight stack or a bar and the
        // board sends its vertical speed (cm/s, positive up) where the angle
        // usually goes.
        let stack = workout.followsHeight

        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Pressable(action: workout.restartSet) {
                    Text("REINICIAR")
                        .font(.text(13, .semibold))
                        .tracking(13 * 0.08)
                        .foregroundStyle(c.ink2)
                        .padding(.horizontal, 14)
                        .frame(height: 44)
                        .overlay(RoundedRectangle(cornerRadius: kRadius).strokeBorder(c.control, lineWidth: 1))
                }
                TextAction(label: "Terminar", size: 15, action: onEnd)
                Spacer()
                SensorBadge()
            }
            .frame(height: 48)
            if !workout.isFree {
                Spacer().frame(height: 20)
                Text(setLabel(workout.supersetLetter, workout.setNumber, workout.exercise))
                    .font(.text(20, .medium))
                    .foregroundStyle(c.ink)
                Spacer().frame(height: 4)
                Text("\(workout.supersetLetter == nil ? "Serie" : "Ronda") \(workout.setNumber) de \(workout.totalSets ?? 0) · objetivo \(workout.targetReps ?? 0)")
                    .font(.text(20))
                    .foregroundStyle(c.ink2)
            }
            Pressable(action: workout.finishSet,
                      label: "\(workout.reps) repeticiones. Toca para terminar la serie.") {
                VStack(spacing: 28) {
                    Text("\(workout.reps)")
                        .font(.number(360))
                        .tracking(-7.2)
                        .foregroundStyle(hit ? c.hitInk : c.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.05)
                        .frame(maxHeight: .infinity)
                    // Not in the mockups: free training needs a way to close a
                    // set, and in a routine it closes early.
                    AppLabel(hit ? "Toca para terminar o sigue sumando" : "Toca el número para terminar la serie",
                             color: c.ink3, alignment: .center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, 16)
            }
            if stack {
                FirmwareCheckBanner(workout: workout)
                    .padding(.bottom, 12)
                LiveTrace(workout: workout)
                    .padding(.bottom, 16)
                SensitivityControl(workout: workout)
                    .padding(.bottom, 20)
                StackSpeed(cmPerSecond: sensor.state.angleDegrees, exercise: workout.exercise)
            } else {
                LiveTrace(workout: workout)
                    .padding(.bottom, 16)
                HStack(spacing: 8) {
                    AppIcon(rising ? .arrowUp : .arrowDown, size: 18, color: c.ink2, strokeWidth: 2)
                    Text(rising ? "SUBIENDO" : "BAJANDO")
                        .font(.text(14, .semibold))
                        .tracking(14 * 0.08)
                        .foregroundStyle(c.ink2)
                    Spacer()
                    Text("\(Int(angle.rounded()))°").font(.number(28)).foregroundStyle(c.ink)
                }
                Spacer().frame(height: 12)
                // The live angle is the signal the counter runs on. Seeing it makes
                // a missed rep diagnosable instead of mysterious: if the bar never
                // reaches the threshold mark, the range of motion is short.
                GeometryReader { geo in
                    let w = geo.size.width
                    ZStack(alignment: .topLeading) {
                        Rectangle().fill(c.track).frame(height: 4).offset(y: 8)
                        Rectangle()
                            .fill(angle >= threshold ? c.mark : c.ink)
                            .frame(width: w * angle / 90, height: 4)
                            .offset(y: 8)
                        Rectangle()
                            .fill(c.mark)
                            .frame(width: 2, height: 20)
                            .offset(x: w * threshold / 90 - 1)
                    }
                }
                .frame(height: 20)
                Spacer().frame(height: 12)
                HStack {
                    Text("0°")
                    Spacer()
                    Text("Umbral \(Int(threshold.rounded()))°")
                    Spacer()
                    Text("90°")
                }
                .font(.text(13))
                .foregroundStyle(c.ink3)
                Spacer().frame(height: 20)
                SensitivityControl(workout: workout)
            }
        }
        .padding(EdgeInsets(top: 0, leading: kGutter, bottom: 40, trailing: kGutter))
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

/// The last seconds of the set as it happens: the height of the stack, or
/// the angle. One wave per rep, so a short or missed rep shows right away.
private struct LiveTrace: View {
    let workout: WorkoutController

    var body: some View {
        let empty = SetTrace(kind: workout.followsHeight ? .height : .angle, sampleHz: TraceRecorder.sampleHz, values: [])
        TraceChart(trace: workout.liveTrace ?? empty, height: 64, liveSeconds: WorkoutController.liveTraceSeconds)
    }
}

/// Warns when the exercise counts by height (stack or bar) but the board
/// stays on another profile: firmware older than profile 2 (or 3) ignores the
/// request and keeps counting by tilt, which cannot count a stack or a bar
/// that does not turn. The board reports its
/// profile in every packet; a short grace period covers the command in flight.
private struct FirmwareCheckBanner: View {
    let workout: WorkoutController
    @Environment(SensorService.self) private var sensor
    @Environment(\.colors) private var c
    @State private var confirmed = false

    private var mismatch: Bool {
        sensor.connected && workout.followsHeight
            && sensor.state.exerciseId != workout.exercise.firmwareProfile
    }

    var body: some View {
        Group {
            if confirmed {
                VStack(alignment: .leading, spacing: 6) {
                    AppLabel("Firmware del sensor desactualizado", color: c.ink)
                    Text("Este ejercicio cuenta por la altura de la "
                        + (workout.exercise.onWeightStack ? "pila de pesas" : "barra")
                        + " y el sensor no conoce ese modo: "
                        + "sigue contando por inclinación, así que el conteo no es fiable. Carga el firmware "
                        + "nuevo en la placa y vuelve a empezar el ejercicio.")
                        .font(.text(15))
                        .foregroundStyle(c.ink2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(c.surface, in: RoundedRectangle(cornerRadius: kRadius))
                .overlay(RoundedRectangle(cornerRadius: kRadius).strokeBorder(c.ink, lineWidth: 1.5))
            }
        }
        .task(id: mismatch) {
            guard mismatch else {
                confirmed = false
                return
            }
            try? await Task.sleep(for: .milliseconds(1500))
            if !Task.isCancelled && mismatch { confirmed = true }
        }
    }
}

/// The set closed and the board is going over it. Usually under a second.
private struct AnalyzingView: View {
    let workout: WorkoutController
    @Environment(\.colors) private var c

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(workout.exercise.name)
                    .font(.text(16))
                    .foregroundStyle(c.ink2)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                SensorBadge()
            }
            .frame(height: 48)
            Spacer(minLength: 0)
            Text("\(workout.reps)")
                .font(.number(200))
                .foregroundStyle(c.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.1)
            Spacer().frame(height: 24)
            ProgressView().tint(c.ink2)
            Spacer().frame(height: 12)
            AppLabel("Revisando la serie", alignment: .center)
            Spacer(minLength: 0)
        }
        .padding(EdgeInsets(top: 0, leading: kGutter, bottom: 40, trailing: kGutter))
    }
}

/// The end-of-set analysis found reps the live count missed. The user
/// confirms them or keeps the live count; nothing is added without asking.
private struct ReviewView: View {
    let workout: WorkoutController
    @Environment(\.colors) private var c

    var body: some View {
        let review = workout.review ?? SetReview(live: workout.reps, found: workout.reps)
        let extra = review.extra
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(workout.exercise.name)
                    .font(.text(16))
                    .foregroundStyle(c.ink2)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                SensorBadge()
            }
            .frame(height: 48)
            Spacer().frame(height: 24)
            AppLabel("Revisión de la serie")
            Spacer().frame(height: 8)
            Text(extra == 1 ? "Encontramos 1 repetición más" : "Encontramos \(extra) repeticiones más")
                .font(.text(36, .medium))
                .foregroundStyle(c.ink)
            Spacer().frame(height: 12)
            Text("Al terminar, el sensor repasó toda la serie y contó repeticiones que el conteo "
                + "en vivo no registró, por ejemplo alguna lenta o a medio recorrido.")
                .font(.text(17))
                .foregroundStyle(c.ink2)
            Spacer(minLength: 24)
            StatPair {
                StatCell(label: "En vivo") {
                    NumberWithUnit(value: "\(review.live)", unit: "reps", size: 64, unitSize: 18)
                }
            } right: {
                StatCell(label: "Con la revisión") {
                    NumberWithUnit(value: "\(review.found)", unit: "reps", size: 64, unitSize: 18, color: c.mark)
                }
            }
            Spacer(minLength: 24)
            PrimaryButton(extra == 1 ? "Sumar 1 · quedan \(review.found)" : "Sumar \(extra) · quedan \(review.found)") {
                workout.resolveReview(addFound: true)
            }
            Spacer().frame(height: 12)
            SecondaryButton("Dejar \(review.live)") {
                workout.resolveReview(addFound: false)
            }
        }
        .padding(EdgeInsets(top: 0, leading: kGutter, bottom: 32, trailing: kGutter))
        .onAppear { tick() }
    }
}

/// Weight stack only: how far the stack rises when the user takes the
/// handle. The board ignores moves of that size, so taking the handle,
/// settling the grip or letting go does not count as a rep. Kept per
/// exercise, since it depends on the machine.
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
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                AppLabel("Sensibilidad")
                Spacer()
                Text(hint(v)).font(.text(13)).foregroundStyle(c.ink3)
            }
            SensitivitySlider(value: v, onChange: workout.setSensitivity)
            HStack {
                Text("Estricto")
                Spacer()
                Text("Flexible")
            }
            .font(.text(12))
            .foregroundStyle(c.ink3)
        }
    }
}

/// Track, lime fill and a knob, in steps of 5.
private struct SensitivitySlider: View {
    let value: Int
    let onChange: (Int) -> Void
    @Environment(\.colors) private var c

    var body: some View {
        GeometryReader { geo in
            let knob: CGFloat = 28
            let width = max(1, geo.size.width - knob)
            let x = CGFloat(value) / 100 * width
            ZStack(alignment: .leading) {
                Capsule().fill(c.track).frame(height: 6)
                Capsule().fill(c.mark).frame(width: x + knob / 2, height: 6)
                Circle()
                    .fill(c.ink)
                    .frame(width: knob, height: knob)
                    .offset(x: x)
            }
            .frame(height: 44)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let raw = (g.location.x - knob / 2) / width * 100
                onChange(Int((min(100, max(0, raw)) / 5).rounded()) * 5)
            })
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
}

/// Live readout for the height profiles: which way the stack or the bar is
/// going and how fast. There is no angle or threshold to show; a rep is a
/// full trip up and back down (down and back up, for a bar that starts high).
private struct StackSpeed: View {
    let cmPerSecond: Double
    let exercise: Exercise
    @Environment(\.colors) private var c

    private var note: String {
        if exercise.onWeightStack { return "Sensor sobre la pila de pesas: cuenta cada subida y bajada completa." }
        if exercise.firmwareProfile == kBarFromTopProfile {
            return "Sensor sobre la barra: cuenta cada bajada y subida; la repetición suma al terminar de subir."
        }
        return "Sensor sobre la barra: cuenta cada subida y bajada completa."
    }

    var body: some View {
        // A few cm/s either way is noise, not movement.
        let direction = cmPerSecond > 3 ? 1 : (cmPerSecond < -3 ? -1 : 0)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if direction != 0 {
                    AppIcon(direction > 0 ? .arrowUp : .arrowDown, size: 18, color: c.ink2, strokeWidth: 2)
                }
                Text(direction > 0 ? "SUBIENDO" : (direction < 0 ? "BAJANDO" : (exercise.onWeightStack ? "PILA QUIETA" : "BARRA QUIETA")))
                    .font(.text(14, .semibold))
                    .tracking(14 * 0.08)
                    .foregroundStyle(c.ink2)
                Spacer()
                NumberWithUnit(value: formatVelocity(abs(cmPerSecond) / 100), unit: "m/s", size: 28, unitSize: 13)
            }
            Text(note)
                .font(.text(13))
                .foregroundStyle(c.ink3)
        }
    }
}

private struct RestView: View {
    let workout: WorkoutController
    let onChangeExercise: () -> Void
    let onEnd: () -> Void
    @Environment(\.colors) private var c
    /// Record picked with the A/B chips; nil means the last one.
    @State private var pickedRecord: Int?

    var body: some View {
        // After a superset round both sets can be corrected.
        let round = workout.isFree ? [] : workout.correctable
        let picked = round.first { $0.id == pickedRecord } ?? round.last
        let onLast = picked == nil || picked?.id == round.last?.id
        let hasChips = round.count > 1
        let last = picked?.record ?? workout.lastRecord
        let next = workout.next
        let total = workout.restTotal
        let velocity = last?.meanVelocity

        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Descanso")
                    .font(.text(20, .medium))
                    .foregroundStyle(c.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // Free training has it at the bottom.
                if !workout.isFree { TextAction(label: "Terminar", size: 15, action: onEnd) }
                SensorBadge()
            }
            .frame(height: 48)
            if workout.isFree, let last {
                Text("\(workout.exercise.name) · serie \(last.setNumber)")
                    .font(.text(16))
                    .foregroundStyle(c.ink2)
            }
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                Text(formatClock(total == nil ? workout.restElapsed : workout.restRemaining))
                    .font(.number(200))
                    .foregroundStyle(c.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.1)
                Spacer().frame(height: 16)
                if let total {
                    ProgressTrack(value: Double(workout.restElapsed) / Double(max(1, total)))
                    Spacer().frame(height: 10)
                    HStack {
                        Text(formatClock(min(total, max(0, workout.restElapsed))))
                        Spacer()
                        Text(formatClock(total))
                    }
                    .font(.text(13))
                    .foregroundStyle(c.ink3)
                } else {
                    AppLabel("Tiempo de descanso", alignment: .center)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
            if hasChips {
                HStack(spacing: 8) {
                    ForEach(round) { entry in
                        FillChip(label: setLabel(entry.letter, entry.round, entry.exercise),
                                 selected: entry.id == picked?.id, fontSize: 14) {
                            if entry.id != picked?.id { tick(); pickedRecord = entry.id }
                        }
                        .accessibilityHint("Muestra esta serie para corregirla")
                    }
                    Spacer(minLength: 0)
                }
                .padding(.bottom, 12)
            }
            StatPair {
                StatCell(label: "Repeticiones") {
                    HStack(alignment: .lastTextBaseline, spacing: 10) {
                        repsValue(last)
                        // Not in the mockups: the sensor can miss a rep, and a
                        // set that came up short should be recorded as it was.
                        if let last {
                            TextAction(label: "Corregir", size: 14, underline: true) {
                                if let picked {
                                    correctReps(picked, workout: workout)
                                } else {
                                    Task {
                                        if let reps = await askReps(
                                            title: "\(workout.exercise.name) · serie \(last.setNumber)",
                                            initial: last.reps, target: last.targetReps
                                        ) {
                                            workout.setLastReps(reps)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            } right: {
                StatCell(label: "Velocidad media") {
                    NumberWithUnit(value: velocity.map(formatVelocity) ?? "—", unit: velocity == nil ? nil : "m/s")
                }
            }
            if onLast, let note = workout.analysisNote {
                Text(note.message)
                    .font(.text(13))
                    .foregroundStyle(c.ink2)
                    .padding(.top, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !hasChips, let trace = last?.trace {
                // The set just done, one wave per rep. The big clock above
                // shrinks to make room. The A/B chips take its place.
                TraceChart(trace: trace, height: 44)
                    .padding(.top, 14)
            }
            HStack {
                AppLabel("Peso usado").frame(maxWidth: .infinity, alignment: .leading)
                WeightStepper(valueKg: last?.weightKg, large: false) { kg in
                    if let picked {
                        workout.setWeight(kg, record: picked.id)
                    } else {
                        workout.setLastWeight(kg)
                    }
                }
            }
            .frame(height: 96)
            // It belongs to the exercise of the last set, counted by the sensor.
            if onLast && (picked.map { $0.exercise.id == workout.exercise.id } ?? true) && !workout.isManual {
                SensitivityControl(workout: workout)
                    .padding(.bottom, 16)
            }
            if workout.isFree {
                PrimaryButton("Siguiente serie", action: workout.startNextSet)
                Spacer().frame(height: 12)
                SecondaryButton("Cambiar ejercicio", action: onChangeExercise)
                TextAction(label: workout.isFree ? "Terminar entrenamiento" : "Terminar", action: onEnd)
                    .frame(maxWidth: .infinity)
            } else if let next {
                Rule()
                Spacer().frame(height: 24)
                AppLabel("Sigue")
                Spacer().frame(height: 6)
                Text("\(setLabel(next.letter, next.setNumber, next.exercise)) · \(next.letter == nil ? "serie" : "ronda") \(next.setNumber) de \(next.totalSets ?? 0)")
                    .font(.text(20, .medium))
                    .foregroundStyle(c.ink)
                Spacer().frame(height: 6)
                Text(targetLine(next.targetReps, next.weightKg))
                    .font(.text(16))
                    .foregroundStyle(c.ink2)
                if workout.swappableItem != nil {
                    SwapAlternativeAction(workout: workout)
                }
                Spacer().frame(height: 12)
                HStack {
                    Text(next.needsReady
                        ? (workout.nextIsManual ? "La siguiente serie va sin sensor." : "Mueve el sensor para la siguiente serie.")
                        : "Empieza sola al terminar el descanso.")
                        .font(.text(13))
                        .foregroundStyle(c.ink3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // Not in the mockups: skipping the rest is a common need.
                    TextAction(label: "Empezar ya", colorKey: \.ink, weight: .semibold, size: 14,
                               action: workout.startNextSet)
                }
            }
        }
        .padding(EdgeInsets(top: 0, leading: kGutter, bottom: 32, trailing: kGutter))
    }

    private func repsValue(_ last: SetRecord?) -> some View {
        let reps = last?.reps ?? 0
        let met = last?.targetReps != nil && reps >= last!.targetReps!
        var text = Text("\(reps)").font(.number(40)).foregroundColor(met ? c.mark : c.ink)
        if let target = last?.targetReps {
            text = text + Text(" / \(target)").font(.number(40)).foregroundColor(c.ink2)
        }
        return text.lineLimit(1).minimumScaleFactor(0.5)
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
    let onEnd: () -> Void
    @Environment(\.colors) private var c
    /// The set whose reps and weight are open for correction.
    @State private var correcting: Int?

    private var manual: Bool { workout.nextIsManual }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("Cambio de ejercicio")
                            .font(.text(20, .medium))
                            .foregroundStyle(c.ink)
                            .accessibilityAddTraits(.isHeader)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        SensorBadge()
                    }
                    .frame(height: 48)
                    ForEach(workout.correctable) { doneRow($0) }
                    if let note = workout.analysisNote {
                        Text(note.message)
                            .font(.text(13))
                            .foregroundStyle(c.ink2)
                            .padding(.top, 10)
                    }
                    if let next = workout.next { nextBlock(next) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EdgeInsets(top: 0, leading: kGutter, bottom: 16, trailing: kGutter))
            }
            PrimaryButton(manual ? "Empezar" : "Sensor listo", action: workout.readyForNext)
                .padding(EdgeInsets(top: 12, leading: kGutter, bottom: 24, trailing: kGutter))
        }
        .onAppear { tick() }
    }

    private func doneRow(_ entry: Correctable) -> some View {
        let label = setLabel(entry.letter, entry.round, entry.exercise)
        let open = correcting == entry.id
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(.text(16))
                        .foregroundStyle(c.ink)
                        .lineLimit(2)
                    Text(entry.record.targetReps.map { "\(entry.record.reps) / \($0) repeticiones" }
                        ?? "\(entry.record.reps) repeticiones")
                        .font(.text(15))
                        .foregroundStyle(c.ink2)
                    Text(entry.record.weightKg.map { "\(formatKg($0)) kg" } ?? "Peso corporal")
                        .font(.text(15))
                        .foregroundStyle(c.ink2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                TextAction(label: open ? "Listo" : "Corregir", size: 14, underline: true) {
                    correcting = open ? nil : entry.id
                }
                .accessibilityLabel(open ? "Cerrar corrección de \(label)" : "Corregir \(label)")
            }
            .frame(minHeight: 56)
            if open {
                HStack {
                    AppLabel("Repeticiones").frame(maxWidth: .infinity, alignment: .leading)
                    CountStepper(value: entry.record.reps) { workout.setReps($0, record: entry.id) }
                }
                .padding(.vertical, 8)
                HStack {
                    AppLabel("Peso usado").frame(maxWidth: .infinity, alignment: .leading)
                    WeightStepper(valueKg: entry.record.weightKg, large: false) {
                        workout.setWeight($0, record: entry.id)
                    }
                }
                .padding(.vertical, 8)
            }
        }
        .padding(.vertical, 6)
        .bottomRule(c.line)
    }

    @ViewBuilder
    private func nextBlock(_ next: PlannedSet) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Only right after A: B after a rest, or after a skip, is not.
            AppLabel(next.letter == "B" && workout.correctable.last?.letter == "A"
                && workout.correctable.last?.round == next.setNumber ? "Sigue · sin descanso" : "Sigue")
            Spacer().frame(height: 6)
            Text(setLabel(next.letter, next.setNumber, next.exercise))
                .font(.text(32, .medium))
                .foregroundStyle(c.ink)
            Spacer().frame(height: 6)
            Text(targetLine(next.targetReps, next.weightKg))
                .font(.text(18))
                .foregroundStyle(c.ink2)
        }
        .padding(.top, 24)
        .accessibilityElement(children: .combine)
        if !manual {
            VStack(alignment: .leading, spacing: 10) {
                AppLabel("Coloca el sensor:")
                HStack(spacing: 14) {
                    AppIcon(next.exercise.placement.icon, size: 40, color: c.ink)
                        .accessibilityHidden(true)
                    Text(next.exercise.placementNote)
                        .font(.text(18))
                        .foregroundStyle(c.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.top, 24)
            .accessibilityElement(children: .combine)
            if let load = next.exercise.load {
                LoadChips(workout: workout, load: load)
                    .padding(.top, 16)
            }
        }
        if workout.swappableItem != nil {
            SwapAlternativeAction(workout: workout)
                .padding(.top, 8)
        }
        Pressable(action: { toggleManual(next) }, label: "Registrar sin sensor") {
            HStack(spacing: 12) {
                Text("Registrar sin sensor")
                    .font(.text(17))
                    .foregroundStyle(c.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // The whole row is the target.
                AppSwitch(value: manual) { _ in }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 64)
        }
        .accessibilityValue(manual ? "Activado" : "Desactivado")
        .accessibilityAddTraits(.isToggle)
        .topRule(c.line)
        .bottomRule(c.line)
        .padding(.top, 12)
        SecondaryButton("No puedo hacerlo ahora", action: cannotDoNow)
            .padding(.top, 20)
        TextAction(label: workout.isFree ? "Terminar entrenamiento" : "Terminar", action: onEnd)
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
    }

    private func toggleManual(_ next: PlannedSet) {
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
        let swappable = workout.swappableItem != nil
        let canSplit = workout.canSplit
        Task {
            let choice: CannotDoChoice? = await OverlayCenter.shared.sheet { finish in
                AnyView(CannotDoSheet(name: name, swappable: swappable, canSplit: canSplit, finish: finish))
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

/// "Terminar": which exercise, or the whole workout.
private struct FinishSheet: View {
    let options: [Finishable]
    let finish: (FinishChoice?) -> Void
    @Environment(\.colors) private var c

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("¿Qué quieres terminar?")
                .font(.text(22, .semibold))
                .foregroundStyle(c.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer().frame(height: 12)
            ForEach(options) { option in
                row("Terminar \(option.letter.map { "\($0) · " } ?? "")\(option.exercise.name)",
                    "No se hacen las series que faltan. Sigue el resto de la rutina.",
                    .exercise(option.id))
            }
            row("Terminar entrenamiento", "Se guardan las series que ya hiciste.", .workout)
            TextAction(label: "Cancelar") { finish(nil) }
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
        }
    }

    private func row(_ title: String, _ detail: String, _ choice: FinishChoice) -> some View {
        Pressable(action: { finish(choice) }) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.text(17, .medium)).foregroundStyle(c.ink)
                Text(detail).font(.text(14)).foregroundStyle(c.ink2)
            }
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .bottomRule(c.line)
        }
    }
}

private struct CannotDoSheet: View {
    let name: String
    let swappable: Bool
    let canSplit: Bool
    let finish: (CannotDoChoice?) -> Void
    @Environment(\.colors) private var c

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("No puedo hacerlo ahora")
                .font(.text(22, .semibold))
                .foregroundStyle(c.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer().frame(height: 12)
            if swappable { row("Cambiar por alternativa", "Mismas series y repeticiones.", .alternative) }
            row("Saltar \(name)", "No se guarda esta serie.", .skip)
            if canSplit { row("Separar biserie", "Solo por hoy: cada ejercicio sigue por su cuenta.", .split) }
            TextAction(label: "Cancelar") { finish(nil) }
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
        }
    }

    private func row(_ title: String, _ detail: String, _ choice: CannotDoChoice) -> some View {
        Pressable(action: { finish(choice) }) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.text(17, .medium)).foregroundStyle(c.ink)
                Text(detail).font(.text(14)).foregroundStyle(c.ink2)
            }
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .bottomRule(c.line)
        }
    }
}

/// A set of an exercise done without the sensor: the user says how many.
private struct ManualSetView: View {
    let workout: WorkoutController
    let onEnd: () -> Void
    @Environment(\.colors) private var c
    @State private var reps: Int?
    /// Outer nil: untouched, the planned weight stays.
    @State private var weight: Double??

    private static let maxReps = 999

    var body: some View {
        let current = reps ?? workout.targetReps ?? 0
        let kg: Double? = weight ?? workout.weightKg
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    AppLabel("Sin sensor")
                        .frame(height: 48)
                    Text(setLabel(workout.supersetLetter, workout.setNumber, workout.exercise))
                        .font(.text(32, .medium))
                        .foregroundStyle(c.ink)
                        .accessibilityAddTraits(.isHeader)
                    Spacer().frame(height: 6)
                    Text("\(workout.supersetLetter == nil ? "Serie" : "Ronda") \(workout.setNumber) de \(workout.totalSets ?? 0) · objetivo \(workout.targetReps ?? 0)")
                        .font(.text(18))
                        .foregroundStyle(c.ink2)
                    AppLabel("Repeticiones")
                        .padding(.top, 32)
                    HStack(spacing: 8) {
                        stepButton(.minus, "Quitar una repetición", current > 0 ? { reps = current - 1 } : nil)
                        Pressable(action: typeReps, label: "\(current) repeticiones. Toca para escribirlas.") {
                            Text("\(current)")
                                .font(.number(120))
                                .foregroundStyle(c.ink)
                                .lineLimit(1)
                                .minimumScaleFactor(0.4)
                                .underline(color: c.control)
                                .frame(maxWidth: .infinity, minHeight: 136)
                        }
                        stepButton(.plus, "Sumar una repetición",
                                   current < Self.maxReps ? { reps = current + 1 } : nil)
                    }
                    .padding(.top, 8)
                    HStack {
                        AppLabel("Peso usado").frame(maxWidth: .infinity, alignment: .leading)
                        WeightStepper(valueKg: kg, large: false) { weight = .some($0) }
                    }
                    .frame(height: 96)
                    .topRule(c.line)
                    .padding(.top, 16)
                    TextAction(label: "Usar el sensor", action: {
                        if let weight { workout.setPlannedWeight(weight) }
                        workout.setManual(false)
                    })
                        .frame(maxWidth: .infinity)
                    TextAction(label: workout.isFree ? "Terminar entrenamiento" : "Terminar", action: onEnd)
                        .frame(maxWidth: .infinity)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EdgeInsets(top: 0, leading: kGutter, bottom: 16, trailing: kGutter))
            }
            PrimaryButton("Guardar serie", action: save)
                .padding(EdgeInsets(top: 12, leading: kGutter, bottom: 24, trailing: kGutter))
        }
    }

    private func save() {
        guard workout.phase == .manual else { return }
        let index = workout.records.count
        workout.finishManualSet(reps: reps ?? workout.targetReps ?? 0)
        // The set is stored with the planned weight; correct it if changed.
        if let weight, workout.records.indices.contains(index), workout.records[index].weightKg != weight {
            workout.setWeight(weight, record: index)
        }
    }

    private func typeReps() {
        Task {
            if let n = await askCount(title: "Repeticiones", initial: reps ?? workout.targetReps ?? 0,
                                      min: 0, max: Self.maxReps) {
                reps = n
            }
        }
    }

    private func stepButton(_ icon: AppIconKind, _ label: String, _ action: (() -> Void)?) -> some View {
        Pressable(action: action.map { step in { tick(); step() } }, label: label) {
            AppIcon(icon, size: 28, color: c.ink)
                .frame(width: 72, height: 72)
                .background(c.surface, in: RoundedRectangle(cornerRadius: kRadius))
                .opacity(action == nil ? 0.4 : 1)
        }
    }
}

// MARK: - Alternatives

/// "Cambiar por alternativa": in a routine, do one of the item's
/// alternatives instead (the machine is taken, say). Shown while calibrating
/// and, for the coming exercise, during the rest.
private struct SwapAlternativeAction: View {
    let workout: WorkoutController

    var body: some View {
        TextAction(label: "Cambiar por alternativa", colorKey: \.ink, size: 14, underline: true) {
            Task { await swapAlternative(workout) }
        }
    }
}

@MainActor
private func swapAlternative(_ workout: WorkoutController) async {
    guard let target = workout.swappableItem else { return }
    if let picked = await askAlternative(options: target.options, currentId: target.currentId) {
        workout.chooseAlternative(picked, forItem: target.index)
    }
}

/// The main exercise of a routine item and its alternatives. Returns the one
/// picked, or nil if dismissed.
@MainActor
private func askAlternative(options: [Exercise], currentId: String) async -> Exercise? {
    await OverlayCenter.shared.sheet { finish in
        AnyView(AlternativeSheet(options: options, currentId: currentId, finish: finish))
    }
}

private struct AlternativeSheet: View {
    let options: [Exercise]
    let currentId: String
    let finish: (Exercise?) -> Void
    @Environment(\.colors) private var c

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("¿Qué vas a hacer?").font(.text(22, .semibold)).foregroundStyle(c.ink)
            Spacer().frame(height: 4)
            Text("Mismas series y repeticiones. El peso es el último que usaste con ese ejercicio.")
                .font(.text(16))
                .foregroundStyle(c.ink2)
            Spacer().frame(height: 12)
            ForEach(Array(options.enumerated()), id: \.element.id) { i, option in
                let selected = option.id == currentId
                Pressable(action: { finish(option) }, label: option.name) {
                    HStack(spacing: 12) {
                        AppIcon(option.equipment.icon, size: 22, color: c.ink2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.name)
                                .font(.text(17, selected ? .semibold : .medium))
                                .foregroundStyle(c.ink)
                                .lineLimit(2)
                            Text(i == 0 ? "Principal · \(option.equipment.label)" : option.equipment.label)
                                .font(.text(14))
                                .foregroundStyle(c.ink2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if selected { AppIcon(.check, size: 22, color: c.mark) }
                    }
                    .frame(minHeight: 64)
                    .bottomRule(c.line)
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}
