// The workouts in progress. A trainer can have several people training at
// once (two clients alternating sets on the same machine, say), at most one
// workout per person: the user or one of their clients.
//
// They share one sensor. Only the focused workout, the one last on screen,
// listens to it; the others are suspended (see WorkoutController.suspend):
// their rest clocks run, but they never read the board or send it anything.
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
        case .calibrating: return w.suspended ? "Serie \(w.setNumber)" : "Calibrando"
        case .counting: return "Serie \(w.setNumber)"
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

    /// In the order they started.
    private(set) var workouts: [ActiveWorkout] = []
    /// The one that has the sensor; nil before any starts and after it ends.
    private(set) var focusedId: UUID?
    /// Most recently focused first: where to go back after a summary.
    @ObservationIgnored private var recent: [UUID] = []
    /// Specs of workouts already ended. A route still carrying one (say, it
    /// was under another screen) must not start it again.
    @ObservationIgnored private var ended: Set<UUID> = []
    /// When the last "rest over" alert went off; they come one at a time.
    @ObservationIgnored private var lastAlert = Date.distantPast

    init(repositories: RepositoryHub, sensor: SensorService, settings: SettingsController) {
        self.repositories = repositories
        self.sensor = sensor
        self.settings = settings
    }

    var focused: ActiveWorkout? { focusedId.flatMap(workout(id:)) }

    func workout(id: UUID) -> ActiveWorkout? { workouts.first { $0.id == id } }

    /// The workout in progress for `client`, or for the user with nil.
    func workout(for client: ClientRef?) -> ActiveWorkout? { workouts.first { $0.client == client } }

    /// The workout to show after one ends: the one focused last.
    var next: ActiveWorkout? { recent.lazy.compactMap(workout(id:)).first ?? workouts.last }

    /// `spec` already ended: its route is stale.
    func hasEnded(_ spec: WorkoutSpec) -> Bool { ended.contains(spec.id) }

    /// Starts the workout of `spec`, which takes the sensor. Already started,
    /// it is only focused.
    @discardableResult
    func start(_ spec: WorkoutSpec) -> ActiveWorkout? {
        if workout(id: spec.id) != nil {
            focus(spec.id)
            return workout(id: spec.id)
        }
        guard !ended.contains(spec.id) else { return nil }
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
        // First the one that had the sensor lets go of it: the new one
        // calibrates right away. Focus moves before, so whatever the
        // suspended one does (its set may close) is already background work.
        let previous = focused
        let active = ActiveWorkout(spec: spec, controller: controller)
        workouts.append(active)
        focusedId = id
        previous?.controller.suspend()
        noteRecent(id)
        controller.start()
        return active
    }

    /// Gives the sensor to workout `id` (its screen appeared). The one that
    /// had it closes or rewinds its set (see WorkoutController.suspend).
    func focus(_ id: UUID) {
        guard let target = workout(id: id) else { return }
        if focusedId != id {
            // Focus first, as in `start`.
            let previous = focused
            focusedId = id
            previous?.controller.suspend()
        }
        noteRecent(id)
        target.controller.resume()
    }

    /// Ends workout `id`: saves what was done (see WorkoutController.finish)
    /// and lets it go. Nil when no set was completed. The session is
    /// committed by the summary's "Listo", as before.
    func finish(_ id: UUID) -> WorkoutSession? {
        guard let index = workouts.firstIndex(where: { $0.id == id }) else { return nil }
        let active = workouts.remove(at: index)
        ended.insert(id)
        recent.removeAll { $0 == id }
        if focusedId == id { focusedId = nil }
        let session = active.controller.finish()
        active.controller.dispose()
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
        recent = []
    }

    private func noteRecent(_ id: UUID) {
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
    }

    /// The rest of a workout in the background ended: a haptic and a note
    /// with whose it is. Several at once make a single alert.
    private func restOver(_ id: UUID) {
        guard let active = workout(id: id), id != focusedId else { return }
        let now = Date()
        guard now.timeIntervalSince(lastAlert) > 2 else { return }
        lastAlert = now
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        showMessage(active.client.map { "Terminó el descanso de \($0.name)." } ?? "Terminó tu descanso.")
    }
}
