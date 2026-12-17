// State of a workout in progress: which exercise and set comes next, what the
// sensor counted, and the rest timer between sets. The screens in
// WorkoutFlowScreen.swift only render this.

import Foundation
import Observation

enum WorkoutPhase {
    case calibrating, counting
    /// The set closed; the board is analysing it (weight stack only).
    case analyzing
    /// The analysis found reps the live count missed; the user decides.
    case reviewing
    case resting
    /// Inside a superset: the user moves the sensor to the exercise of `next`
    /// and says when it is ready.
    case transitioning
    /// A set of an exercise done without the sensor: the user types the reps.
    case manual
    case finished
}

/// What happened with the end-of-set analysis of the last set, shown on the
/// rest screen so it is clear whether the second count ran at all.
enum AnalysisNote: Equatable {
    /// It found the same reps as the live count.
    case matched(Int)
    /// It found fewer; the live count stays (it is never lowered).
    case fewer(found: Int, live: Int)
    /// The user added the reps it found.
    case added(extra: Int, total: Int)
    /// The user kept the live count.
    case keptLive(live: Int, found: Int)
    /// The board has no analysis. `knowsStack`: it does count on the stack,
    /// so it is likely iOS remembering the old firmware's services.
    case unsupported(knowsStack: Bool)
    /// The board answered that it had nothing recorded for this set.
    case notRecorded
    /// No answer in time.
    case noAnswer

    var message: String {
        switch self {
        case .matched(let n):
            return "Revisión de la serie: coincide con el conteo en vivo (\(n))."
        case .fewer(let found, let live):
            return "Revisión de la serie: contó \(found); se mantiene el conteo en vivo (\(live))."
        case .added(let extra, let total):
            return "Revisión de la serie: sumaste \(extra) \(plural(extra, "repetición", "repeticiones")) (\(total) en total)."
        case .keptLive(let live, let found):
            return "Revisión de la serie: encontró \(found); dejaste el conteo en vivo (\(live))."
        case .unsupported(let knowsStack):
            return knowsStack
                ? "Revisión de la serie no disponible. Si ya cargaste el firmware más reciente, olvida el "
                    + "sensor en Ajustes → Bluetooth del iPhone para que iOS vuelva a leerlo."
                : "Revisión de la serie no disponible: el sensor necesita el firmware más reciente."
        case .notRecorded:
            return "Revisión de la serie: el sensor no tenía la serie grabada."
        case .noAnswer:
            return "Revisión de la serie: el sensor no respondió a tiempo."
        }
    }
}

/// Reps the end-of-set analysis found beyond the live count.
struct SetReview: Equatable {
    let live: Int
    let found: Int
    var extra: Int { found - live }
}

/// What the next set will be, for the "Sigue" block on the rest screen.
struct PlannedSet {
    var exercise: Exercise
    /// Its round. Skipped sets count, so it can be ahead of the number the
    /// set is recorded with.
    let setNumber: Int
    var totalSets: Int?
    var targetReps: Int?
    var weightKg: Double?
    /// Nil in free training.
    var itemIndex: Int?
    /// "A" or "B" inside a superset.
    var letter: String?
    /// The user has to move the sensor back before it starts (B -> A).
    var needsReady = false
}

/// A set of the round just done, for the corrections on the rest screen.
struct Correctable: Identifiable {
    /// Index of the record.
    let id: Int
    let letter: String?
    /// The round it was done in. Skipped sets count, unlike in the record's
    /// `setNumber`, so it matches the label on the counter.
    let round: Int
    let exercise: Exercise
    let record: SetRecord
}

/// An exercise of the routine that can be ended before all its sets.
struct Finishable: Identifiable {
    /// Routine item.
    let id: Int
    let letter: String?
    let exercise: Exercise
}

/// A set under way when another person's workout took the sensor: what it
/// had counted, to go on from after calibrating again.
private struct PausedSet {
    let reps: Int
    let maxAngle: Double
    let velocities: [Double]
    let tracer: TraceRecorder
}

/// A timer on the main run loop that also fires while scrolling.
@MainActor
final class MainTimer {
    private var timer: Timer?

    func schedule(after seconds: TimeInterval, repeats: Bool = false, _ block: @escaping @MainActor () -> Void) {
        cancel()
        let timer = Timer(timeInterval: seconds, repeats: repeats) { _ in
            MainActor.assumeIsolated { block() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
    }
}

@MainActor
@Observable
final class WorkoutController {
    /// Seconds without a new rep, once the target is reached, before the set
    /// closes on its own.
    static let autoFinishDelay: TimeInterval = 3

    @ObservationIgnored let repository: GymRepository
    @ObservationIgnored let sensor: SensorService
    /// Where the sensitivity of each exercise is kept; without it the setting
    /// lasts only for this workout.
    @ObservationIgnored let settings: SettingsController?
    /// As it is done today: without the items whose exercise is not in the
    /// catalog, and with only valid supersets.
    let routine: Routine?
    let startedAt: Date

    /// Generated here, not by the server, so a workout done without signal
    /// already has its final id and uploading it twice stores it once.
    @ObservationIgnored private let sessionId = newId()
    private(set) var exercise: Exercise
    private(set) var records: [SetRecord] = []
    /// The routine item of each record (0 in free training).
    private(set) var recordItems: [Int] = []
    private var recordRounds: [Int] = []
    /// Indexes of the records made since the last rest; they stay until the
    /// next record after it.
    private var roundRecords: [Int] = []
    /// The rest of `roundRecords` is over.
    private var rested = false

    private(set) var phase: WorkoutPhase = .calibrating
    private var sequencer: WorkoutSequencer
    /// Only changes when a set starts.
    private var itemIndex = 0
    private(set) var setNumber = 1

    /// Weight changes made during the workout, per routine item.
    private var weightOverrides: [Int: Double?] = [:]
    /// The exercise each routine item is done with: the main one or the
    /// alternative picked.
    private var chosenExercises: [Exercise]
    /// Items done without the sensor for the rest of the workout.
    private var manualItems: Set<Int> = []
    /// What the sensor had counted when the set under way went on without it.
    private(set) var manualStart: Int?
    private var freeWeight: Double?

    // Live tracking of the current set.
    /// What the board counted in this set since the last reset.
    @ObservationIgnored private var lastRepCount = 0
    /// Reps of this set counted before a pause (see `PausedSet`); the board
    /// counts from 0 again after it, so the set's reps are both added.
    private(set) var repOffset = 0
    /// The set under way when another person's workout took the sensor:
    /// what it had counted, kept until it calibrates again and goes on.
    @ObservationIgnored private var paused: PausedSet?
    /// Reps of the set paused by switching to another person; nil when no
    /// set is paused.
    private(set) var pausedReps: Int?
    /// After asking the board to reset, packets with the old count can still
    /// arrive; they are ignored until it reports 0 (or a second passes).
    @ObservationIgnored private var awaitingResetSince: Date?
    @ObservationIgnored private var maxAngle = 0.0
    @ObservationIgnored private var velocities: [Double] = []
    /// The movement of the current set, drawn on the summary.
    @ObservationIgnored private var tracer = TraceRecorder()
    /// The last seconds of the current set, drawn live on the counter.
    private(set) var liveTrace: SetTrace?
    static let liveTraceSeconds = 10.0
    /// The board's reference is still good for `exercise`: the sensor has not
    /// moved since it was captured.
    @ObservationIgnored private var calibrated = false
    @ObservationIgnored private let autoFinish = MainTimer()

    // Rest.
    private var restStartedAt: Date?
    @ObservationIgnored private let restTicker = MainTimer()
    private(set) var next: PlannedSet?
    private(set) var review: SetReview?
    /// Outcome of the analysis of the set just finished (weight stack only).
    private(set) var analysisNote: AnalysisNote?
    private var restItemIndex = 0
    /// Bumped by the rest ticker so the clock on screen refreshes.
    private var now = Date()

    @ObservationIgnored private var started = false
    @ObservationIgnored private var disposed = false
    @ObservationIgnored private var listener: UUID?

    /// Another workout has the sensor (see WorkoutCenter): nothing is read
    /// from the board or sent to it until `resume`. Rests go on.
    private(set) var suspended = false
    /// Its screen is in the stack. Off screen it keeps the sensor and a set
    /// under way goes on, but no new set starts on its own (someone else's
    /// warm-up would be counted): it waits for `screenAppeared`.
    @ObservationIgnored var onScreen = true
    /// Called once when the rest of a routine ends off screen; the next set
    /// waits for the workout to be on screen again.
    @ObservationIgnored var onRestOver: (() -> Void)?
    /// Suspended and on screen, it needs the sensor now (a set is about to
    /// calibrate): the center gives it the sensor and calls `resume`.
    @ObservationIgnored var onNeedsSensor: (() -> Void)?
    /// Whether it may take the sensor without being asked: not while another
    /// person's set is being counted with it.
    @ObservationIgnored var mayTakeSensor: (() -> Bool)?
    /// On screen, a set needs the sensor (its rest is over, or it waits to
    /// calibrate), but the sensor is counting another person's set: it waits
    /// for "Empezar serie" or "Usar el sensor".
    private(set) var waitingForSensor = false
    /// Called when this workout stops counting a set with the sensor (it was
    /// recorded, paused or the workout ended): a workout waiting on screen
    /// may take the sensor now.
    @ObservationIgnored var onSensorFree: (() -> Void)?
    /// The user asked for the sensor ("Usar el sensor", or "Empezar serie"
    /// while waiting): the next calibration takes it even from a set being
    /// counted.
    @ObservationIgnored private var forcingSensor = false

    /// `choices`: alternatives picked before starting, by the item's index in
    /// `routine`.
    init(routine: Routine, choices: [Int: String] = [:], repository: GymRepository, sensor: SensorService,
         settings: SettingsController? = nil) {
        self.repository = repository
        self.sensor = sensor
        self.settings = settings
        // Pairs that lost a member dissolve, so the filter goes first.
        let kept = routine.items.indices.filter { repository.catalog.exercise(routine.items[$0].exerciseId) != nil }
        let known = kept.map { routine.items[$0] }.normalizedSupersets()
        var chosen = known.compactMap { repository.catalog.exercise($0.exerciseId) }
        var weights: [Int: Double?] = [:]
        for (index, original) in kept.enumerated() {
            guard let id = choices[original], id != known[index].exerciseId,
                  known[index].alternativeIds.contains(id),
                  let picked = repository.catalog.exercise(id) else { continue }
            chosen[index] = picked
            weights[index] = .some(Self.alternativeWeight(picked, item: known[index], repository))
        }
        var performed = routine
        performed.items = known
        self.routine = performed
        sequencer = WorkoutSequencer(items: known.map { SequenceItem(sets: $0.sets, group: $0.supersetGroup) })
        chosenExercises = chosen
        weightOverrides = weights
        // Only with nothing to do is there no exercise; start() ends it.
        exercise = chosen.first ?? Exercise(id: "", name: "", muscleGroup: .core, equipment: .bodyweight,
                                            placement: .body, placementNote: "")
        startedAt = Date()
    }

    init(freeExercise: Exercise, weightKg: Double?, repository: GymRepository, sensor: SensorService,
         settings: SettingsController? = nil) {
        self.repository = repository
        self.sensor = sensor
        self.settings = settings
        routine = nil
        sequencer = WorkoutSequencer(items: [])
        chosenExercises = []
        exercise = freeExercise
        freeWeight = weightKg
        startedAt = Date()
    }

    var isFree: Bool { routine == nil }
    var lastRecord: SetRecord? { records.last }

    var item: RoutineItem? {
        guard let routine, routine.items.indices.contains(itemIndex) else { return nil }
        return routine.items[itemIndex]
    }
    var totalSets: Int? { item?.sets }
    var targetReps: Int? { item?.reps }

    var weightKg: Double? { isFree ? freeWeight : plannedWeight(itemIndex) }

    /// "A" or "B" when the current item is in a superset not split today.
    var supersetLetter: String? { letter(itemIndex) }

    /// The current item is done without the sensor.
    var isManual: Bool { manualItems.contains(itemIndex) }

    /// The item of `next` is done without the sensor.
    var nextIsManual: Bool { next?.itemIndex.map(manualItems.contains) ?? false }

    /// What the sensor counted, plus what was counted before a pause. While
    /// the sensor moves, or is not used, its count belongs to another set.
    var reps: Int {
        switch phase {
        case .transitioning, .manual: 0
        // Until the board confirms the reset, its count is the set before
        // (or someone else's, after a pause).
        case .counting where repOffset > 0 && awaitingResetSince != nil: repOffset
        default: repOffset + max(0, sensor.state.repCount)
        }
    }

    private func letter(_ index: Int) -> String? {
        sequencer.partner(of: index).map { index < $0 ? "A" : "B" }
    }

    private var sensitivities: [String: Int] = [:]

    /// Developer mode: records every set for the developer panel.
    @ObservationIgnored private var dev: DevCaptureRecorder?
    @ObservationIgnored private var devLive = 0
    @ObservationIgnored private var devFound: Int?
    /// The capture of the set just recorded, so the screen can ask how many
    /// reps were really done. Nil outside developer mode.
    private(set) var lastCaptureId: String?

    /// How strict the counter is on this exercise: 0 counts only full reps,
    /// 100 also short or incomplete ones.
    var sensitivity: Int { sensitivity(of: sensitivityTarget) }

    private func sensitivity(of exercise: Exercise) -> Int {
        sensitivities[exercise.id] ?? settings?.sensitivity(exercise.id) ?? SettingsController.defaultSensitivity
    }

    /// While moving the sensor, the exercise it is moving to.
    private var sensitivityTarget: Exercise {
        if phase == .transitioning, let next { return next.exercise }
        return exercise
    }

    func setSensitivity(_ value: Int) {
        let v = min(100, max(0, value))
        guard v != sensitivity else { return }
        let target = sensitivityTarget
        sensitivities[target.id] = v
        settings?.setSensitivity(target.id, v)
        // Otherwise it is sent when that exercise calibrates.
        guard phase != .transitioning, !isManual, !suspended else { return }
        sensor.setSensitivity(v)
        dev?.event("sensitivity", Double(v))
    }

    var targetReached: Bool { targetReps != nil && reps >= targetReps! }

    /// Seconds since the rest started.
    var restElapsed: Int {
        guard let start = restStartedAt else { return 0 }
        return Int(now.timeIntervalSince(start))
    }

    /// Planned rest of the set just finished; nil in free training.
    var restTotal: Int? {
        guard let routine, !records.isEmpty else { return nil }
        return routine.items[restItemIndex].restSeconds
    }

    var restRemaining: Int { max(0, (restTotal ?? 0) - restElapsed) }

    /// The planned rest is over and the next set has not started: it only
    /// stays so while suspended or off screen (otherwise it starts on its
    /// own).
    var restOver: Bool { phase == .resting && restTotal != nil && restRemaining <= 0 }

    /// Mean velocity of the last finished set.
    var lastSetVelocity: Double? { lastRecord?.meanVelocity }

    /// Starts the first set.
    ///
    /// `takingSensor`: another workout has the sensor. This one starts
    /// suspended and takes it (see `onNeedsSensor`) when its first set
    /// calibrates, even from a set being counted: starting it was asking for
    /// it. A routine with nothing left to do, or a first set without the
    /// sensor, leaves the other workout alone.
    func start(takingSensor: Bool = false) {
        guard !started else { return }
        started = true
        if takingSensor {
            suspended = true
            forcingSensor = true
        } else {
            listener = sensor.addListener { [weak self] in self?.onSensor() }
        }
        // Only for the first set: a picker answering later asks normally.
        defer { forcingSensor = false }
        if !isFree {
            guard let first = sequencer.nextItem, let planned = plan(first) else {
                phase = .finished
                return
            }
            begin(planned, recalibrate: true)
            return
        }
        beginExercise()
    }

    /// Starts `planned` as the current set.
    private func begin(_ planned: PlannedSet, recalibrate: Bool) {
        let sameExercise = planned.exercise.id == exercise.id
        next = nil
        manualStart = nil
        if let index = planned.itemIndex { itemIndex = index }
        setNumber = planned.setNumber
        exercise = planned.exercise
        if isManual {
            beginManual()
        } else if sameExercise && calibrated && sensor.freshReference && !recalibrate {
            phase = .counting
            resetTracking()
            resetBoardCount()
            devBegin()
            dev?.event("counting")
        } else {
            beginExercise()
        }
    }

    private func beginExercise() {
        // A picker can answer after the workout was left.
        if disposed { return }
        phase = .calibrating
        manualStart = nil
        calibrated = false
        resetTracking()
        let force = forcingSensor
        forcingSensor = false
        // The sensor is another workout's: it calibrates on `resume`. On
        // screen the sensor comes now, unless it is counting another
        // person's set and nobody asked to take it: then the set waits.
        if suspended {
            guard onScreen else { return }
            if force || (mayTakeSensor?() ?? true) {
                onNeedsSensor?()
            } else {
                waitingForSensor = true
            }
            return
        }
        devBegin()
        dev?.event("calibrating")
        sensor.beginCalibration(profile: exercise.firmwareProfile, sensitivity: sensitivity)
    }

    /// Nothing is read from the sensor or sent to it until the next
    /// calibration.
    private func beginManual() {
        // Change phase first: cancelling can notify right back.
        phase = .manual
        waitingForSensor = false
        calibrated = false
        resetTracking()
        // What a paused set had counted is carried by the caller (manualStart).
        dropPaused()
        // A capture of the calibration under way is thrown away; devBegin
        // makes a new recorder for the next set with the sensor.
        dev?.stop()
        dev = nil
        lastCaptureId = nil
        cancelCalibration()
    }

    /// Stops the calibration under way, unless the sensor is another
    /// workout's now.
    private func cancelCalibration() {
        if !suspended { sensor.cancelCalibration() }
    }

    private func resetTracking() {
        lastRepCount = 0
        repOffset = 0
        maxAngle = 0
        velocities.removeAll()
        tracer.reset()
        liveTrace = nil
        autoFinish.cancel()
    }

    /// The paused set goes on: its reps, speeds, range and movement become
    /// the current set's again. The board's count starts from 0 on top.
    private func restorePaused() {
        guard let paused else { return }
        repOffset = paused.reps
        maxAngle = paused.maxAngle
        velocities = paused.velocities
        tracer = paused.tracer
        // The pause is not part of the movement.
        tracer.continueAfterGap()
        dropPaused()
    }

    private func dropPaused() {
        paused = nil
        pausedReps = nil
    }

    private func onSensor() {
        if disposed { return }
        let state = sensor.state
        switch phase {
        case .calibrating:
            if sensor.freshReference {
                // Change phase before resetting: the reset notifies right back.
                phase = .counting
                calibrated = true
                resetTracking()
                // A set paused by switching person continues from its count.
                restorePaused()
                resetBoardCount()
                dev?.event("counting")
            }
        case .counting:
            if let since = awaitingResetSince {
                if state.repCount != 0 && Date().timeIntervalSince(since) < 1 { return }
                awaitingResetSince = nil
            }
            maxAngle = max(maxAngle, state.angleDegrees)
            tracer.add(state.angleDegrees)
            liveTrace = tracer.live(onStack: followsHeight, seconds: Self.liveTraceSeconds)
            if state.repCount > lastRepCount {
                lastRepCount = state.repCount
                dev?.event("rep", Double(state.repCount))
                if let v = state.lastRepVelocity { velocities.append(v) }
                if targetReached {
                    autoFinish.schedule(after: Self.autoFinishDelay) { [weak self] in self?.finishSet() }
                }
            } else if state.repCount < lastRepCount {
                // The board was reset (button or reconnect). The reps it
                // counted are still this set's: they carry on top, like
                // after a pause ("Reiniciar" is what starts over).
                dev?.event("boardReset", Double(state.repCount))
                repOffset += lastRepCount
                lastRepCount = 0
            }
        case .analyzing, .reviewing, .resting, .transitioning, .manual, .finished:
            break
        }
    }

    /// "Reiniciar": start the current set over.
    func restartSet() {
        guard phase == .counting else { return }
        resetTracking()
        resetBoardCount()
        dev?.event("restart")
    }

    private func resetBoardCount() {
        guard !suspended else { return }
        awaitingResetSince = Date()
        sensor.resetCount()
    }

    private func devBegin() {
        devFound = nil
        if dev == nil && settings?.developerMode == true { dev = DevCaptureRecorder(sensor: sensor) }
        dev?.begin(exercise, setNumber: setNumber, targetReps: targetReps, sensitivity: sensitivity)
    }

    /// Weight stack: the board sends the stack's speed where the angle goes.
    /// The board counts by height (stack or bar), records the set and can
    /// go over it when it closes.
    var followsHeight: Bool { exercise.followsHeight }

    /// Close the current set and move to rest, or to the end of the workout.
    /// On the weight stack the board first analyses the set; if it finds reps
    /// the live count missed, the user confirms them before the set is saved.
    func finishSet() {
        guard phase == .counting else { return }
        autoFinish.cancel()
        let live = reps
        analysisNote = nil
        devLive = live
        dev?.event("finish", Double(live))
        guard followsHeight else {
            recordSet(reps: live)
            return
        }
        guard sensor.supportsSetAnalysis else {
            analysisNote = .unsupported(knowsStack: sensor.state.exerciseId == exercise.firmwareProfile)
            recordSet(reps: live)
            return
        }
        phase = .analyzing
        let recorded = records.count
        // The board only recorded what came after a pause.
        let offset = repOffset
        Task { [weak self] in
            guard let self else { return }
            let analysis = await self.sensor.analyzeSet()
            guard self.phase == .analyzing, self.records.count == recorded, !self.disposed else { return }
            guard let analysis else {
                self.analysisNote = .noAnswer
                self.recordSet(reps: live)
                return
            }
            self.dev?.event("analysis", Double(analysis.found))
            if analysis.status != .unavailable { self.devFound = analysis.found }
            guard analysis.status != .unavailable else {
                self.analysisNote = .notRecorded
                self.recordSet(reps: live)
                return
            }
            // The count is only ever corrected upwards.
            let found = analysis.found + offset
            if found > live {
                self.review = SetReview(live: live, found: found)
                self.phase = .reviewing
            } else {
                self.analysisNote = found == live
                    ? .matched(live) : .fewer(found: found, live: live)
                self.recordSet(reps: live)
            }
        }
    }

    /// The user's answer on the review screen.
    func resolveReview(addFound: Bool) {
        guard phase == .reviewing, let review else { return }
        self.review = nil
        dev?.event("review", addFound ? 1 : 0)
        analysisNote = addFound
            ? .added(extra: review.extra, total: review.found)
            : .keptLive(live: review.live, found: review.found)
        recordSet(reps: addFound ? review.found : review.live)
    }

    /// Records the current set and moves on to what follows it.
    private func recordSet(reps: Int) {
        appendRecord(reps: reps)
        defer { if !suspended { onSensorFree?() } }
        guard !isFree else {
            rest(after: 0, then: PlannedSet(exercise: exercise, setNumber: setNumber + 1, weightKg: freeWeight))
            return
        }
        advance(after: itemIndex)
        // The last set has no rest screen to show the analysis on. Not while
        // another workout is on screen: it would read as that one's.
        if phase == .finished, !suspended, let analysisNote { showMessage(analysisNote.message) }
    }

    private func appendRecord(reps: Int) {
        let manual = phase == .manual
        // A set with fewer reps than planned, even zero, is still a set: the
        // history should show where the effort dropped off.
        records.append(SetRecord(
            exerciseId: exercise.id,
            setNumber: isFree ? setNumber : recordItems.filter { $0 == itemIndex }.count + 1,
            reps: reps,
            targetReps: targetReps,
            weightKg: weightKg,
            meanVelocity: manual || velocities.isEmpty
                ? nil : velocities.reduce(0, +) / Double(velocities.count),
            // On the stack the "angle" is a speed, not a range of motion.
            rangeDegrees: !manual && !followsHeight && maxAngle > 0 ? maxAngle : nil,
            completedAt: Date(),
            trace: manual ? nil : tracer.trace(onStack: followsHeight)
        ))
        recordItems.append(itemIndex)
        recordRounds.append(setNumber)
        if rested {
            roundRecords = []
            rested = false
        }
        roundRecords.append(records.count - 1)
        sequencer.complete(itemIndex)
        if let dev { lastCaptureId = dev.finish(live: devLive, analysisFound: devFound, recorded: reps) }
    }

    /// The item whose rest is still to be taken: the last one recorded in the
    /// round.
    private var pendingRest: Int? { rested ? nil : roundRecords.last.map { recordItems[$0] } }

    /// What follows a set of `item`, recorded or skipped.
    private func advance(after item: Int) {
        switch sequencer.step(after: item) {
        case .end:
            end()
        case .transition(let index):
            guard let planned = plan(index) else { return end() }
            transition(to: planned)
        case .rest(let index, let needsReady):
            // After skipping B the rest may lead from A to B too: the sensor
            // still has to be moved.
            let moves = pendingRest != nil && sequencer.partner(of: index) == pendingRest
            guard let planned = plan(index, needsReady: needsReady || moves) else { return end() }
            if let pendingRest {
                rest(after: pendingRest, then: planned)
            } else {
                // Nothing done in this round, so no rest. Nobody has had time
                // to move the sensor: wait for the user.
                transition(to: planned)
            }
        }
    }

    private func end() {
        restTicker.cancel()
        restStartedAt = nil
        next = nil
        phase = .finished
    }

    private func rest(after item: Int, then planned: PlannedSet) {
        restItemIndex = item
        next = planned
        waitingForSensor = false
        phase = .resting
        restStartedAt = Date()
        now = Date()
        restTicker.schedule(after: 0.25, repeats: true) { [weak self] in
            guard let self, self.phase == .resting else { return }
            self.now = Date()
            guard !self.isFree && self.restRemaining <= 0 else { return }
            if !self.onScreen {
                // Nobody is looking: the next set waits for the screen, and
                // the clock stops at zero.
                self.restTicker.cancel()
                self.onRestOver?()
            } else {
                self.startAfterRest()
            }
        }
    }

    /// The rest is over with the workout on screen: the next set starts,
    /// unless the sensor is counting another person's set. Then it waits for
    /// "Empezar serie" (`startNextSet`), which takes the sensor anyway.
    private func startAfterRest() {
        if suspended && !(mayTakeSensor?() ?? true) {
            restTicker.cancel()
            waitingForSensor = true
            return
        }
        startNextSet()
    }

    private func transition(to planned: PlannedSet) {
        restTicker.cancel()
        restStartedAt = nil
        next = planned
        waitingForSensor = false
        calibrated = false
        resetTracking()
        phase = .transitioning
    }

    private func plan(_ index: Int, needsReady: Bool = false) -> PlannedSet? {
        guard let routine, routine.items.indices.contains(index) else { return nil }
        let item = routine.items[index]
        return PlannedSet(exercise: chosenExercises[index], setNumber: sequencer.round(of: index),
                          totalSets: item.sets, targetReps: item.reps, weightKg: plannedWeight(index),
                          itemIndex: index, letter: letter(index), needsReady: needsReady)
    }

    /// End the rest and start the planned set. Recalibrates when the
    /// exercise changes, since the sensor probably moved. Going back to the
    /// first exercise of a superset, the user moves the sensor first.
    func startNextSet() {
        guard phase == .resting, let planned = next else { return }
        restTicker.cancel()
        restStartedAt = nil
        rested = true
        // Pressed while waiting, it takes the sensor from the other set.
        forcingSensor = waitingForSensor
        waitingForSensor = false
        if planned.needsReady {
            transition(to: planned)
        } else {
            begin(planned, recalibrate: false)
        }
    }

    // MARK: - Supersets

    /// "Sensor listo": the sensor is on the exercise of `next`.
    func readyForNext() {
        guard phase == .transitioning, let planned = next else { return }
        begin(planned, recalibrate: true)
    }

    /// Skips the set of `next`: nothing is recorded.
    func skipNext() {
        guard phase == .transitioning, let index = next?.itemIndex else { return }
        sequencer.complete(index)
        advance(after: index)
    }

    /// Both exercises of the superset still have sets, so splitting it
    /// changes something.
    var canSplit: Bool {
        guard phase == .transitioning, let index = next?.itemIndex,
              let partner = sequencer.partner(of: index) else { return false }
        return [index, partner].allSatisfy { sequencer.done[$0] < sequencer.items[$0].sets }
    }

    /// "Separar por hoy": first what is left of one exercise, then the other.
    func splitSuperset() {
        guard canSplit, let index = next?.itemIndex, let group = sequencer.items[index].group else { return }
        sequencer.dissolve(group)
        if let item = pendingRest {
            advance(after: item)
        } else if let first = sequencer.nextItem, let planned = plan(first) {
            // The rest was already taken.
            transition(to: planned)
        }
    }

    // MARK: - Ending an exercise early

    /// The exercises that can be ended now: the current one (or the one
    /// coming), and the other one of its superset.
    var finishable: [Finishable] {
        guard !isFree else { return [] }
        let base: Int?
        switch phase {
        case .calibrating, .counting, .analyzing, .reviewing, .manual: base = itemIndex
        case .resting, .transitioning: base = next?.itemIndex
        case .finished: base = nil
        }
        guard let base else { return [] }
        return ([base] + [sequencer.partner(of: base)].compactMap { $0 }).sorted()
            .filter { sequencer.setsLeft($0) > 0 }
            .map { Finishable(id: $0, letter: letter($0), exercise: chosenExercises[$0]) }
    }

    /// "Terminar ejercicio": its remaining sets are not done. A set in
    /// progress with reps is recorded as usual, analysis included.
    func finishExercise(_ item: Int) {
        guard finishable.contains(where: { $0.id == item }) else { return }
        sequencer.exhaust(item)
        switch phase {
        case .counting where item == itemIndex && reps > 0:
            finishSet()
        case .calibrating where item == itemIndex && paused != nil:
            // A paused set with reps is recorded with them, like one counting.
            autoFinish.cancel()
            analysisNote = nil
            cancelCalibration()
            restorePaused()
            recordSet(reps: repOffset)
        case .calibrating where item == itemIndex, .counting where item == itemIndex,
             .manual where item == itemIndex:
            leaveSet()
            advance(after: item)
        case .resting:
            // The rest goes on; only what follows it changes. It may be about
            // to end, so another exercise waits for the sensor to be moved.
            guard let index = sequencer.nextItem,
                  let planned = plan(index, needsReady: index != restItemIndex)
            else { return end() }
            next = planned
        case .transitioning:
            // Ending the other exercise leaves the one coming as it was.
            if sequencer.nextItem != next?.itemIndex { advance(after: item) }
        default:
            // The set being analysed is still recorded, and then it moves on;
            // the other exercise of the superset just has no sets left.
            break
        }
    }

    /// Drops the set in progress without recording it.
    private func leaveSet() {
        autoFinish.cancel()
        analysisNote = nil
        calibrated = false
        resetTracking()
        dropPaused()
        dev?.stop()
        dev = nil
        lastCaptureId = nil
        // Change phase first: cancelling can notify right back.
        phase = .transitioning
        cancelCalibration()
    }

    // MARK: - Without the sensor

    /// "Registrar sin sensor", for the rest of the workout: the item
    /// calibrating or counting, or the one of `next` while moving the sensor.
    func setManual(_ on: Bool) {
        guard !isFree else { return }
        switch phase {
        case .calibrating:
            guard on else { return }
            // A paused set goes on by hand from what it had counted.
            let carried = pausedReps
            manualItems.insert(itemIndex)
            analysisNote = nil
            beginManual()
            manualStart = carried
        case .counting:
            // The connection was lost: the set goes on from what was counted.
            // Not `reps`, which can still be the count of the set before.
            guard on else { return }
            let counted = repOffset + lastRepCount
            manualItems.insert(itemIndex)
            analysisNote = nil
            beginManual()
            manualStart = counted > 0 ? counted : nil
        case .transitioning:
            guard let index = next?.itemIndex else { return }
            if on { manualItems.insert(index) } else { manualItems.remove(index) }
        case .manual:
            // Back to the sensor: it may have moved, so it calibrates again.
            guard !on else { return }
            manualItems.remove(itemIndex)
            beginExercise()
        default:
            return
        }
    }

    /// The weight for this and the following sets of the current item, changed
    /// before the set is recorded.
    func setPlannedWeight(_ kg: Double?) {
        guard !isFree, phase == .manual else { return }
        weightOverrides[itemIndex] = .some(kg)
    }

    /// The reps of the set done without the sensor.
    func finishManualSet(reps: Int) {
        guard phase == .manual, reps >= 0 else { return }
        analysisNote = nil
        recordSet(reps: reps)
    }

    // MARK: - Alternatives

    /// Planned weight of a routine item, with any change made during the
    /// workout.
    private func plannedWeight(_ index: Int) -> Double? {
        if let override = weightOverrides[index] { return override }
        guard let routine, routine.items.indices.contains(index) else { return nil }
        return routine.items[index].weightKg
    }

    /// The routine item whose exercise can still be swapped for one of its
    /// alternatives: the one calibrating, or the one coming after the rest or
    /// the transition. Nil when that item has no alternatives. Inside a
    /// superset, the exercise of the other item is not an option.
    var swappableItem: (index: Int, options: [Exercise], currentId: String)? {
        guard let routine else { return nil }
        let index: Int
        let currentId: String
        switch phase {
        case .calibrating:
            // Not halfway through a paused set.
            guard paused == nil else { return nil }
            index = itemIndex
            currentId = exercise.id
        case .resting, .transitioning:
            guard let next, let nextIndex = next.itemIndex else { return nil }
            index = nextIndex
            currentId = next.exercise.id
        default:
            return nil
        }
        guard routine.items.indices.contains(index) else { return nil }
        let taken = sequencer.partner(of: index).map { chosenExercises[$0].id }
        let options = routine.items[index].optionIds.compactMap(repository.catalog.exercise)
            .filter { $0.id == currentId || $0.id != taken }
        guard options.count > 1 else { return nil }
        return (index, options, currentId)
    }

    /// Do `newExercise` instead for the routine item at `index`, with the
    /// same sets and reps. The weight becomes the last one used with it (or
    /// the planned one, when going back to the main exercise). Ignored when
    /// that item is no longer the swappable one, say because the rest ended
    /// while choosing.
    func chooseAlternative(_ newExercise: Exercise, forItem index: Int) {
        guard let routine, let target = swappableItem, target.index == index,
              target.options.contains(where: { $0.id == newExercise.id }),
              newExercise.id != target.currentId else { return }
        let item = routine.items[index]
        chosenExercises[index] = newExercise
        if newExercise.id == item.exerciseId {
            weightOverrides[index] = nil
        } else {
            weightOverrides[index] = .some(Self.alternativeWeight(newExercise, item: item, repository))
        }
        if phase == .calibrating {
            exercise = newExercise
            beginExercise()
        } else {
            // It recalibrates when it starts, since the exercise changes.
            next?.exercise = newExercise
            next?.weightKg = plannedWeight(index)
        }
    }

    /// The last weight used with an alternative, or else the planned one.
    private static func alternativeWeight(_ exercise: Exercise, item: RoutineItem,
                                          _ repository: GymRepository) -> Double? {
        exercise.equipment == .bodyweight ? nil : repository.lastWeight(exercise.id) ?? item.weightKg
    }

    /// The machine in this gym is loaded the other way (stack or plates):
    /// remember it and recalibrate with the matching counting profile. Only
    /// before any rep of the exercise is counted: while calibrating, or for
    /// `next` while moving the sensor.
    func setLoad(_ load: MachineLoad) {
        guard phase == .calibrating || phase == .transitioning else { return }
        let target = phase == .transitioning ? next?.exercise : exercise
        guard let target, target.load != nil, target.load != load else { return }
        repository.catalog.setLoad(load, for: target.id)
        let changed = target.withLoad(load)
        for i in chosenExercises.indices where chosenExercises[i].id == target.id {
            chosenExercises[i] = changed
        }
        if phase == .transitioning {
            next?.exercise = changed
        } else {
            exercise = changed
            beginExercise()
        }
    }

    /// Free training: switch exercise during the rest.
    func changeExercise(_ newExercise: Exercise) {
        guard isFree, phase == .resting else { return }
        restTicker.cancel()
        restStartedAt = nil
        next = nil
        rested = true
        exercise = newExercise
        setNumber = 1
        freeWeight = repository.lastWeight(newExercise.id)
        beginExercise()
    }

    /// Records of the round just done, oldest first: two after a round of a
    /// superset.
    var correctable: [Correctable] {
        roundRecords.compactMap { index in
            let record = records[index]
            let item = recordItems[index]
            // An alternative may have been picked for the item since.
            let inUse = isFree ? exercise : chosenExercises[item]
            guard let done = inUse.id == record.exerciseId ? inUse : repository.catalog.exercise(record.exerciseId)
            else { return nil }
            return Correctable(id: index, letter: letter(item), round: recordRounds[index], exercise: done, record: record)
        }
    }

    func setLastWeight(_ kg: Double?) { setWeight(kg, record: records.count - 1) }
    func setLastReps(_ reps: Int) { setReps(reps, record: records.count - 1) }

    /// "Peso usado" on the rest screen corrects a set and carries over to the
    /// following sets of the same item.
    func setWeight(_ kg: Double?, record index: Int) {
        guard records.indices.contains(index) else { return }
        records[index].weightKg = kg
        let done = records[index].exerciseId
        if isFree {
            guard done == exercise.id else { return }
            freeWeight = kg
            next?.weightKg = kg
        } else {
            let item = recordItems[index]
            // Not when its next sets are with another exercise.
            guard chosenExercises[item].id == done else { return }
            weightOverrides[item] = .some(kg)
            if next?.itemIndex == item { next?.weightKg = kg }
        }
    }

    /// "Corregir" on the rest screen: the sensor can miss or double-count a
    /// rep, and the history should hold what was really done.
    func setReps(_ reps: Int, record index: Int) {
        guard reps >= 0, records.indices.contains(index) else { return }
        records[index].reps = reps
    }

    /// Ends the workout. Returns the saved session, or nil when no set was
    /// completed. Without `save` it is only returned: for an account that is
    /// already gone, so nothing is written into it.
    func finish(save: Bool = true) -> WorkoutSession? {
        // A set in progress with reps counts. Ending the workout does not wait
        // for the analysis: the set keeps its live count. In the other phases
        // the sensor's count belongs to no set.
        switch phase {
        case .counting, .analyzing:
            let live = reps
            if phase == .analyzing || live > 0 {
                devLive = live
                appendRecord(reps: live)
            }
        case .reviewing:
            if let review { appendRecord(reps: review.live) }
            review = nil
        case .calibrating:
            // A set paused by switching person counts with its reps.
            if let reps = pausedReps {
                restorePaused()
                devLive = reps
                appendRecord(reps: reps)
            }
        default:
            break
        }
        next = nil
        restStartedAt = nil
        phase = .finished
        stopTimers()
        sensor.removeListener(listener)
        listener = nil
        cancelCalibration()
        dev?.stop()
        dev = nil
        if records.isEmpty { return nil }
        let session = WorkoutSession(
            id: sessionId,
            routineId: routine?.id,
            title: routine?.name ?? "Entrenamiento libre",
            startedAt: startedAt,
            endedAt: Date(),
            sets: records,
            plannedExercises: routine?.items.count ?? 0
        )
        if save { repository.saveSession(session) }
        return session
    }

    private func stopTimers() {
        autoFinish.cancel()
        restTicker.cancel()
    }

    func dispose() {
        disposed = true
        stopTimers()
        sensor.removeListener(listener)
        listener = nil
        cancelCalibration()
        dev?.stop()
        dev = nil
    }


    // MARK: - Sharing the sensor

    /// Another workout takes the sensor (see WorkoutCenter). A set being
    /// counted pauses: its reps, speeds and movement are kept, and after
    /// calibrating again it goes on from them (see `restorePaused`). A set
    /// that reached its target, or that the board is analysing, is recorded
    /// with the live count; a review keeps waiting for its answer. Rests,
    /// moves between exercises and sets without the sensor just go on.
    func suspend() {
        guard started, !suspended, !disposed else { return }
        // Nothing from the board reaches this workout from now on.
        sensor.removeListener(listener)
        listener = nil
        autoFinish.cancel()
        // The capture belongs to the sensor's set: it goes with it, and no
        // "¿cuántas hiciste?" pops up over the other workout.
        dev?.stop()
        dev = nil
        lastCaptureId = nil
        switch phase {
        case .analyzing:
            // The analysis that may be on its way finds the set recorded and
            // is ignored.
            let live = reps
            suspended = true
            analysisNote = nil
            recordSet(reps: live)
        case .reviewing:
            // The board already answered: the question waits for the screen.
            suspended = true
        case .counting where targetReached:
            // The set was about to close on its own: it closes now, with the
            // live count (the board's analysis would be the next person's).
            let counted = repOffset + lastRepCount
            suspended = true
            analysisNote = nil
            recordSet(reps: counted)
        case .counting:
            // What this set counted, before the pause too. Not `reps`: right
            // after the reset the board can still report the set before.
            let counted = repOffset + lastRepCount
            if counted > 0 {
                paused = PausedSet(reps: counted, maxAngle: maxAngle, velocities: velocities, tracer: tracer)
                pausedReps = counted
            }
            // Change phase first: cancelling can notify right back.
            phase = .calibrating
            resetTracking()
            sensor.cancelCalibration()
            suspended = true
        case .calibrating:
            // A set paused before stays paused.
            resetTracking()
            sensor.cancelCalibration()
            suspended = true
        default:
            suspended = true
        }
        calibrated = false
    }

    /// Its screen is back. A set under way goes on as it was (with the
    /// sensor, or paused). Suspended, it takes the sensor only if it needs it
    /// now: a set to calibrate. A rest that ended meanwhile starts the next
    /// set, calibrating first (the sensor may have moved), unless another
    /// person's set is being counted: then it waits for "Empezar serie".
    func screenAppeared() {
        onScreen = true
        switch phase {
        case .calibrating where suspended:
            // Not from a set being counted: that waits for "Usar el sensor".
            if mayTakeSensor?() ?? true {
                onNeedsSensor?()
            } else {
                waitingForSensor = true
            }
        case .resting where !isFree && restRemaining <= 0:
            calibrated = false
            startAfterRest()
        default:
            break
        }
    }

    /// Its screen left the stack. A set under way goes on; whatever comes
    /// next calibrates first, since the sensor may be moved meanwhile.
    func screenLeft() {
        onScreen = false
        calibrated = false
    }

    /// On screen and waiting for the sensor, the set counting with it ended:
    /// the wait is looked at again, as if the screen had just appeared.
    func sensorFreed() {
        guard onScreen, waitingForSensor, !disposed else { return }
        waitingForSensor = false
        screenAppeared()
    }

    /// The workout has the sensor again. The board's reference belongs to
    /// another person or exercise, so the next set with the sensor always
    /// calibrates first, and the count is reset before counting (see
    /// `onSensor`).
    func resume() {
        guard started, suspended, !disposed else { return }
        suspended = false
        calibrated = false
        waitingForSensor = false
        listener = sensor.addListener { [weak self] in self?.onSensor() }
        if phase == .calibrating { beginExercise() }
    }

    /// "Usar el sensor": the set waiting to calibrate takes the sensor from
    /// the other person's set, which pauses.
    func takeSensor() {
        guard suspended, onScreen, phase == .calibrating else { return }
        onNeedsSensor?()
    }

    /// A set is being counted with the sensor (or closing on the board):
    /// another workout must not take the sensor without being asked.
    var countingSet: Bool { !suspended && (phase == .counting || phase == .analyzing) }
}
