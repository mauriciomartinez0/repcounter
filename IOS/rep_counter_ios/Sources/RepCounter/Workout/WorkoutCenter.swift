// The workouts in progress. A trainer can have several people training at
// once (two clients alternating sets on the same machine, say), at most one
// workout per person: the user or one of their clients.
//
// They share one sensor, which belongs to the workout that needs it, not to
// the one on screen. The owner keeps it while the trainer looks at someone
// resting, or leaves the screen: its set keeps counting. It changes hands
// only when another workout needs it: a set to calibrate, a new workout, or
// "Empezar serie". A rest that ends on screen does not take it from a set
// being counted; it waits for "Empezar serie". The owner's set then pauses
// and goes on from its count when it gets the sensor back. Workouts without
// the sensor are suspended (see WorkoutController.suspend): their rest
// clocks run, but they never read the board or send it anything. No
// workout starts a new set on its own while off screen.
//
// The center owns the controllers: one is created when its workout starts
// and disposed when it ends, whatever screens come and go in between.
// Nothing is kept if the app is closed, as before.

import Foundation
import Observation
import UIKit

/// A workout in progress and whose it is.
struct ActiveWorkout: Identifiable {
    let spec: WorkoutSpec
    let controller: WorkoutController

    /// The spec's id, which the workout route carries.
    var id: UUID { spec.id }
    /// The trainer's client it is recorded for; nil for the user.
    var client: ClientRef? { spec.client }
    /// "Tú" or the client's name.
    var name: String { client?.name ?? "Tú" }

    /// "Pierna A", or the exercise of a free workout.
    var title: String {
        switch spec.kind {
        case .routine(let routine): routine.name
        case .free(let exercise, _): exercise.name
        }
    }

    /// What it is doing, in a couple of words: "Descansando 1:20", "Serie 2",
    /// "Listo".
    @MainActor var status: String {
        let w = controller
        switch w.phase {
        case .calibrating:
            if w.suspended, let paused = w.pausedReps {
                return "Serie \(w.setNumber) · \(paused) \(plural(paused, "rep", "reps")) (pausada)"
            }
            return w.suspended ? "Serie \(w.setNumber)" : "Calibrando"
        case .counting: return "Serie \(w.setNumber) · \(w.reps) \(plural(w.reps, "rep", "reps"))"
        case .analyzing, .reviewing: return "Revisando"
        case .resting:
            if w.restOver { return "Listo" }
            return "Descansando " + formatClock(w.restTotal == nil ? w.restElapsed : w.restRemaining)
        case .transitioning: return "Cambio"
        case .manual: return "Manual"
        case .finished: return "Terminado"
        }
    }

    /// Waiting for the trainer: its rest ended, or it has nothing left.
    @MainActor var needsAttention: Bool { controller.restOver || controller.phase == .finished }
}

/// "tu entrenamiento y el de Ana", for messages about several workouts.
func describeWorkouts(_ list: [ActiveWorkout]) -> String {
    let parts = list.enumerated().map { i, workout in
        guard let client = workout.client else { return "tu entrenamiento" }
        return i == 0 ? "el entrenamiento de \(client.name)" : "el de \(client.name)"
    }
    guard parts.count > 1 else { return parts.first ?? "" }
    return parts.dropLast().joined(separator: ", ") + " y " + parts[parts.count - 1]
}

@MainActor
@Observable
final class WorkoutCenter {
    @ObservationIgnored private let repositories: RepositoryHub
    @ObservationIgnored private let sensor: SensorService
    @ObservationIgnored private let settings: SettingsController
    /// For clients who claimed their data: same person, new id.
    @ObservationIgnored private let trainer: TrainerController

    /// In the order they started.
    private(set) var workouts: [ActiveWorkout] = []
    /// The workout on screen, or the last one that was: the pill leads back
    /// to it. Nil before any starts and after it ends.
    private(set) var focusedId: UUID?
    /// The workout whose screen is in the stack, if any.
    private(set) var visibleId: UUID?
    /// The workout that has the sensor (not suspended); nil when none does.
    private(set) var ownerId: UUID?
    /// Most recently focused first: where to go back after a summary.
    @ObservationIgnored private var recent: [UUID] = []
    /// Specs of workouts already ended. A route still carrying one (say, it
    /// was under another screen) must not start it again.
    @ObservationIgnored private var ended: Set<UUID> = []
    /// When the current "rest over" alert went off, and whose rests it
    /// names: the ones that end close together share one message.
    @ObservationIgnored private var lastAlert = Date.distantPast
    @ObservationIgnored private var alerted: [ClientRef?] = []

    init(repositories: RepositoryHub, sensor: SensorService, settings: SettingsController,
         trainer: TrainerController) {
        self.repositories = repositories
        self.sensor = sensor
        self.settings = settings
        self.trainer = trainer
    }

    var focused: ActiveWorkout? { focusedId.flatMap(workout(id:)) }

    /// The workout that has the sensor.
    var owner: ActiveWorkout? { ownerId.flatMap(workout(id:)) }

    func workout(id: UUID) -> ActiveWorkout? { workouts.first { $0.id == id } }

    /// The workout in progress for `client`, or for the user with nil. A
    /// client who claimed their data is the same person under either id.
    func workout(for client: ClientRef?) -> ActiveWorkout? {
        workouts.first { samePerson($0.client, client) }
    }

    private func samePerson(_ a: ClientRef?, _ b: ClientRef?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return a == b || trainer.movedClients.contains { move in
            (move.old == a && move.new == b) || (move.old == b && move.new == a)
        }
    }

    /// The workout to show after one ends: the one focused last.
    var next: ActiveWorkout? { recent.lazy.compactMap(workout(id:)).first ?? workouts.last }

    /// Starts the workout of `spec`, which takes the sensor when its first
    /// set calibrates. Already started,
    /// it is only focused. If the same person already has another one in
    /// progress, that one is returned instead: one workout per person. With
    /// `spec.replaces`, that workout is ended first (saved, no summary).
    @discardableResult
    func start(_ spec: WorkoutSpec) -> ActiveWorkout? {
        if workout(id: spec.id) != nil {
            focus(spec.id)
            return workout(id: spec.id)
        }
        guard !ended.contains(spec.id) else { return nil }
        if let old = spec.replaces, let replaced = workout(id: old) {
            if endAll(where: { $0.id == old }) > 0 {
                showMessage(replaced.client.map { "Se guardó el entrenamiento de \($0.name)." }
                    ?? "Se guardó tu entrenamiento.")
            }
        }
        if let running = workout(for: spec.client) {
            // One per person: a second start for them is a bug in a caller
            // (makeRoom asks first). Logged, not asserted: the test builds
            // on the phone are debug ones, and going to the running workout
            // is safe.
            #if DEBUG
            NSLog("WorkoutCenter.start: %@ already has workout %@, not %@",
                  running.name, running.id.uuidString, spec.id.uuidString)
            #endif
            focus(running.id)
            return running
        }
        // The repository of the person it is for: a client's, or the user's.
        let repository = repositories.repository(for: spec.client)
        let controller: WorkoutController
        switch spec.kind {
        case .routine(let routine):
            controller = WorkoutController(routine: routine, choices: spec.choices, repository: repository,
                                           sensor: sensor, settings: settings)
        case .free(let exercise, let weightKg):
            controller = WorkoutController(freeExercise: exercise, weightKg: weightKg, repository: repository,
                                           sensor: sensor, settings: settings)
        }
        let id = spec.id
        controller.onRestOver = { [weak self] in self?.restOver(id) }
        controller.onNeedsSensor = { [weak self] in self?.acquire(id) }
        controller.mayTakeSensor = { [weak self] in self?.mayTake(id) ?? true }
        controller.onSensorFree = { [weak self] in self?.sensorFree(from: id) }
        let active = ActiveWorkout(spec: spec, controller: controller)
        workouts.append(active)
        focusedId = id
        visibleId = id
        noteRecent(id)
        if owner == nil {
            ownerId = id
            controller.start()
            if controller.phase == .finished { ownerId = nil }
        } else {
            // The one with the sensor keeps it until the new one's first set
            // calibrates (see `acquire`): then its set pauses. A routine with
            // nothing to do leaves it alone.
            controller.start(takingSensor: true)
        }
        return active
    }

    /// Workout `id` is on screen. It takes the sensor only if it needs it
    /// (see WorkoutController.screenAppeared): looking at someone resting
    /// leaves the sensor with the set being counted.
    func focus(_ id: UUID) {
        guard let target = workout(id: id) else { return }
        focusedId = id
        visibleId = id
        noteRecent(id)
        target.controller.screenAppeared()
    }

    /// Gives the sensor to workout `id`, which needs it now. The owner's set
    /// pauses (see WorkoutController.suspend). Owner first, so whatever the
    /// suspended one does is already background work.
    private func acquire(_ id: UUID) {
        guard ownerId != id, let target = workout(id: id) else { return }
        let previous = owner
        ownerId = id
        previous?.controller.suspend()
        target.controller.resume()
    }

    /// Workout `id` may take the sensor on its own: nobody has it, or the
    /// owner is not counting a set.
    private func mayTake(_ id: UUID) -> Bool {
        guard let owner, owner.id != id else { return true }
        return !owner.controller.countingSet
    }

    /// The screen of workout `id` left the stack (not just covered by the
    /// picker or the connection screen). It keeps the sensor and its set
    /// goes on, but it starts no new set on its own until its screen is
    /// back (see WorkoutController.onScreen).
    func screenLeft(_ id: UUID) {
        if visibleId == id { visibleId = nil }
        workout(id: id)?.controller.screenLeft()
    }

    /// Workout `id` stopped counting a set with the sensor. If it is the
    /// owner, the workout on screen may be waiting for the sensor: it looks
    /// again. Later, not from inside the owner's own change.
    private func sensorFree(from id: UUID) {
        guard ownerId == id || ownerId == nil else { return }
        Task { @MainActor [weak self] in
            guard let self, let visibleId = self.visibleId, visibleId != self.ownerId else { return }
            self.workout(id: visibleId)?.controller.sensorFreed()
        }
    }

    /// Ends workout `id`: saves what was done (see WorkoutController.finish)
    /// and lets it go. Nil when no set was completed. The session is
    /// committed by the summary's "Listo", as before. Without `save` the
    /// session is only returned (see WorkoutController.finish).
    func finish(_ id: UUID, save: Bool = true) -> WorkoutSession? {
        guard let index = workouts.firstIndex(where: { $0.id == id }) else { return nil }
        let active = workouts.remove(at: index)
        ended.insert(id)
        recent.removeAll { $0 == id }
        if focusedId == id { focusedId = nil }
        if visibleId == id { visibleId = nil }
        let owned = ownerId == id
        if owned { ownerId = nil }
        let session = active.controller.finish(save: save)
        active.controller.dispose()
        // The sensor is free: a workout waiting on screen may take it.
        if owned { sensorFree(from: id) }
        return session
    }

    /// Ends the workouts that match without going through their summaries:
    /// what was done is saved and goes to the server. Returns how many saved
    /// something.
    @discardableResult
    func endAll(where matches: (ActiveWorkout) -> Bool = { _ in true }) -> Int {
        var saved = 0
        for active in workouts where matches(active) {
            if let session = finish(active.id) {
                active.controller.repository.commitSession(session.id)
                saved += 1
            }
        }
        return saved
    }

    /// Drops every workout without saving: the session ended and their
    /// accounts are gone from this phone.
    func discardAll() {
        for active in workouts {
            ended.insert(active.id)
            active.controller.dispose()
        }
        workouts = []
        focusedId = nil
        visibleId = nil
        ownerId = nil
        recent = []
    }

    private func noteRecent(_ id: UUID) {
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
    }

    /// The rest of a workout that is not on screen ended: a haptic and a note
    /// with whose it is. Rests ending close together share one message
    /// ("Terminó el descanso de B y C") and one haptic.
    private func restOver(_ id: UUID) {
        guard let active = workout(id: id) else { return }
        let now = Date()
        if now.timeIntervalSince(lastAlert) > 4 {
            alerted = []
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        lastAlert = now
        if !alerted.contains(where: { $0 == active.client }) { alerted.append(active.client) }
        showMessage(Self.restOverMessage(alerted))
    }

    /// "Terminó tu descanso y el de Ana", "Terminó el descanso de B y C".
    private static func restOverMessage(_ owners: [ClientRef?]) -> String {
        let me = owners.contains { $0 == nil }
        let names = owners.compactMap { $0?.name }
        let list = names.count > 1
            ? names.dropLast().joined(separator: ", ") + " y " + names[names.count - 1]
            : names.first ?? ""
        if me {
            return names.isEmpty ? "Terminó tu descanso." : "Terminó tu descanso y el de \(list)."
        }
        return "Terminó el descanso de \(list)."
    }
}
