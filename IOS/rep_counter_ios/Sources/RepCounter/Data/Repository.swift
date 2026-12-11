// The user's data from the API, usable without network.
//
// Every change is applied to the local copy first (the screen updates right
// away, even in a gym with no signal) and queued in an "outbox". Sync pushes
// the outbox and then pulls what changed on the server, in the order the API
// expects (see rep_counter_api/README.md):
//
//   catalog → routines → sessions (uploads, then corrections and deletions)
//   → favorites → pull routines → pull sessions → pull favorites
//
// The API makes retries safe: ids are generated here and uploading the same
// session twice stores it once. So a change only leaves the outbox when the
// server confirmed it or refused it for good.
//
// A repository belongs to an owner: the signed-in user (`.me`), or one of a
// trainer's clients (`.client`), whose data the trainer reads and writes
// through /trainer/clients/{id}. A client's copy lives inside the trainer's
// folder, and its sync skips the catalog (CatalogStore, shared) and
// favorites (clients have none through the trainer).

import Foundation
import Observation

enum SyncStatus { case idle, syncing, offline, error }

/// A change waiting to reach the server.
private final class Op {
    /// putRoutine, deleteRoutine, uploadSession, editSession, deleteSession,
    /// favorite.
    let type: String
    let id: String
    /// favorite: true to add, false to remove.
    let on: Bool?
    /// uploadSession: false while the summary can still correct it.
    var ready: Bool

    init(_ type: String, _ id: String, on: Bool? = nil, ready: Bool = true) {
        self.type = type
        self.id = id
        self.on = on
        self.ready = ready
    }

    func toJSON() -> JSON { ["type": type, "id": id, "on": orNull(on), "ready": ready] }

    static func fromJSON(_ j: JSON) -> Op? {
        guard let type = jsonString(j["type"]), let id = jsonString(j["id"]) else { return nil }
        return Op(type, id, on: jsonBool(j["on"]), ready: jsonBool(j["ready"]) ?? true)
    }
}

/// Thrown when the user changed mid-sync; the rest of that sync is dropped.
private struct UserChanged: Error {}

/// A trainer's client, as screens and routes carry it. Two refs are the same
/// client when the ids match, whatever name each one has.
struct ClientRef: Hashable {
    let id: String
    let name: String

    static func == (a: ClientRef, b: ClientRef) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Whose data a repository holds.
enum RepositoryOwner: Equatable {
    /// The signed-in user.
    case me
    /// A client of the signed-in trainer.
    case client(ClientRef)
}

@MainActor
@Observable
final class GymRepository {
    private static let batchSize = 50
    /// In a client's folder: who the client is.
    static let clientFile = "client"

    @ObservationIgnored let api: ApiClient
    @ObservationIgnored let store: FileLocalStore
    /// The exercise catalog, shared by every repository.
    @ObservationIgnored let catalog: CatalogStore
    @ObservationIgnored let owner: RepositoryOwner
    @ObservationIgnored var debounce: Duration = .milliseconds(800)
    @ObservationIgnored var retryEvery: Duration = .seconds(30)

    /// The signed-in user. For a client's repository, the trainer.
    private(set) var userId: String?
    private(set) var routines: [Routine] = []
    /// Newest first.
    private(set) var sessions: [WorkoutSession] = []
    private(set) var favoriteIds: Set<String> = []
    private var outbox: [Op] = []
    @ObservationIgnored private var routinesCursor: String?
    @ObservationIgnored private var sessionsCursor: String?

    private(set) var syncStatus: SyncStatus = .idle
    /// Changes made on this phone that the server does not have yet.
    var pendingChanges: Int { outbox.count }
    private(set) var lastSyncedAt: Date?
    /// Something the server refused for good (shown in Ajustes).
    private(set) var syncIssue: String?

    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var again = false
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?

    /// A client's repository: the server no longer lets the trainer in (the
    /// link ended). Sync stops, but the copy stays (a workout may still be
    /// going on); RepositoryHub takes it from there.
    @ObservationIgnored var onClientGone: ((GymRepository) -> Void)?
    /// The server refused a change for good because of who manages the data
    /// (a trainer's routine, a session the trainer did not record). The
    /// local copy goes back to the server's; this explains why.
    @ObservationIgnored var onRefused: ((String) -> Void)?
    /// The routines or sessions must be fetched whole again to undo a change
    /// the server refused.
    @ObservationIgnored private var refetchRoutines = false
    @ObservationIgnored private var refetchSessions = false
    /// Set once the server said this client is not linked anymore.
    private(set) var clientGone = false
    /// A client without the app who claimed their data into an account of
    /// their own: the server answers for them under this new id. Sync stops
    /// here, like `clientGone`, and RepositoryHub moves what is pending.
    private(set) var clientMovedTo: ClientRef?
    @ObservationIgnored var onClientMoved: ((GymRepository, ClientRef) -> Void)?

    init(api: ApiClient, store: FileLocalStore, catalog: CatalogStore, owner: RepositoryOwner = .me) {
        self.api = api
        self.store = store
        self.catalog = catalog
        self.owner = owner
    }

    /// The client whose data this is; nil for the signed-in user's own.
    var client: ClientRef? {
        if case .client(let ref) = owner { return ref }
        return nil
    }

    /// The API path of an own-data route for this owner.
    private func path(_ route: String) -> String {
        switch owner {
        case .me: route
        case .client(let ref): "/trainer/clients/\(ref.id)\(route)"
        }
    }

    // MARK: - Local copy

    /// Folder of this owner's copy: the user's, or the client's inside the
    /// trainer's (so signing out deletes both).
    private var folder: String {
        switch owner {
        case .me: "users/\(userId ?? "")"
        case .client(let ref): "users/\(userId ?? "")/clients/\(ref.id)"
        }
    }

    private func file(_ name: String) -> String { "\(folder)/\(name).json" }

    private func readJSON(_ name: String) -> Any? {
        guard let raw = store.read(name), let data = raw.data(using: .utf8) else { return nil }
        // A damaged file is refetched from the server.
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    private func writeJSON(_ name: String, _ value: Any) {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]),
              let text = String(data: data, encoding: .utf8)
        else { return }
        store.write(name, text)
    }

    /// Loads the data of `userId` (nil when signed out).
    func switchUser(_ userId: String?) {
        guard userId != self.userId else { return }
        debounceTask?.cancel()
        retryTask?.cancel()
        self.userId = userId
        routines = []
        sessions = []
        favoriteIds = []
        outbox = []
        routinesCursor = nil
        sessionsCursor = nil
        syncIssue = nil
        lastSyncedAt = nil
        syncStatus = .idle
        refetchRoutines = false
        refetchSessions = false
        clientGone = false
        clientMovedTo = nil

        guard userId != nil else { return }
        routines = (readJSON(file("routines")) as? [Any] ?? [])
            .compactMap { ($0 as? JSON).flatMap { try? Routine(json: $0) } }
        sessions = (readJSON(file("sessions")) as? [Any] ?? [])
            .compactMap { ($0 as? JSON).flatMap { try? WorkoutSession(json: $0) } }
        favoriteIds = Set((readJSON(file("favorites")) as? [Any] ?? []).compactMap { $0 as? String })
        outbox = (readJSON(file("outbox")) as? [Any] ?? [])
            .compactMap { ($0 as? JSON).flatMap(Op.fromJSON) }
        // The app closed before "Listo": those workouts are final now.
        for op in outbox { op.ready = true }
        if let cursors = readJSON(file("cursors")) as? JSON {
            routinesCursor = jsonString(cursors["routines"])
            sessionsCursor = jsonString(cursors["sessions"])
            lastSyncedAt = ISODate.parse(cursors["lastSyncedAt"])
        }
        if let client {
            // So RepositoryHub can find this copy again (pending changes
            // included) without the client's screen being open.
            writeJSON(file(Self.clientFile), ["id": client.id, "name": client.name])
        }
        Task { await sync() }
    }

    /// Deletes this phone's copy of the current user's data, pending changes
    /// included. Used when signing out.
    func discardUserData() {
        guard userId != nil else { return }
        let folder = self.folder
        switchUser(nil)
        store.deleteAll(folder)
    }

    private func saveRoutines() { writeJSON(file("routines"), routines.map { $0.toJSON() }) }
    private func saveSessions() { writeJSON(file("sessions"), sessions.map { $0.toJSON() }) }
    private func saveFavorites() { writeJSON(file("favorites"), Array(favoriteIds)) }
    private func saveOutbox() { writeJSON(file("outbox"), outbox.map { $0.toJSON() }) }
    private func saveCursors() {
        writeJSON(file("cursors"), [
            "routines": orNull(routinesCursor),
            "sessions": orNull(sessionsCursor),
            "lastSyncedAt": orNull(lastSyncedAt.map(ISODate.string)),
        ])
    }

    // MARK: - Derived data

    func routine(_ id: String) -> Routine? { routines.first { $0.id == id } }

    func duplicateRoutine(_ id: String) -> Routine {
        var copy = routine(id)!
        copy.id = ""
        copy.name = "\(copy.name) (copia)"
        // The copy belongs to whoever duplicated it, not to a trainer.
        copy.assignedBy = nil
        copy.sourceRoutineId = nil
        return saveRoutine(copy)
    }

    /// Exercises done most recently, newest first.
    func recentExercises(limit: Int = 6) -> [Exercise] {
        var ids: [String] = []
        outer: for session in sessions {
            for set in session.sets.reversed() {
                if !ids.contains(set.exerciseId) { ids.append(set.exerciseId) }
                if ids.count >= limit { break outer }
            }
        }
        return ids.compactMap(catalog.exercise)
    }

    var favoriteExercises: [Exercise] { catalog.exercises.filter { favoriteIds.contains($0.id) } }

    /// Weight used the last time this exercise was done.
    func lastWeight(_ exerciseId: String) -> Double? {
        for session in sessions {
            for set in session.sets.reversed() where set.exerciseId == exerciseId && set.weightKg != nil {
                return set.weightKg
            }
        }
        return nil
    }

    /// The session of the same routine that came before `session`.
    func previousSession(_ session: WorkoutSession) -> WorkoutSession? {
        guard let routineId = session.routineId else { return nil }
        return sessions.first {
            $0.id != session.id && $0.routineId == routineId && $0.startedAt < session.startedAt
        }
    }

    /// Exercises that have at least one set with a weight, most recently
    /// done first.
    func exercisesWithWeight() -> [Exercise] {
        var ids: [String] = []
        for session in sessions {
            for set in session.sets where set.weightKg != nil && !ids.contains(set.exerciseId) {
                ids.append(set.exerciseId)
            }
        }
        return ids.compactMap(catalog.exercise)
    }

    /// Every session that included `exerciseId`, oldest first, paired with its
    /// sets of that exercise.
    func historyFor(_ exerciseId: String) -> [(WorkoutSession, [SetRecord])] {
        var result: [(WorkoutSession, [SetRecord])] = []
        for session in sessions.reversed() {
            let sets = session.sets.filter { $0.exerciseId == exerciseId }
            if !sets.isEmpty { result.append((session, sets)) }
        }
        return result
    }

    /// Every session done from routine `routineId`, oldest first.
    func sessionsOf(routine routineId: String) -> [WorkoutSession] {
        sessions.reversed().filter { $0.routineId == routineId }
    }

    /// Routines with at least one session, most recently trained first. A
    /// deleted routine still shows, under the title of its last session.
    func trainedRoutines() -> [(id: String, name: String)] {
        var result: [(id: String, name: String)] = []
        for session in sessions {
            guard let id = session.routineId, !result.contains(where: { $0.id == id }) else { continue }
            result.append((id, routine(id)?.name ?? session.title))
        }
        return result
    }

    // MARK: - Changes made on this phone

    private func enqueue(_ op: Op, replaces: ((Op) -> Bool)? = nil) {
        if let replaces { outbox.removeAll(where: replaces) }
        outbox.append(op)
    }

    @discardableResult
    func saveRoutine(_ routine: Routine) -> Routine {
        var saved = routine
        // Signed out there is no account to save it in.
        guard userId != nil else { return saved }
        if saved.id.isEmpty { saved.id = newId() }
        saved.editedAt = Date()
        // Set by the server: the editor builds the routine anew without them.
        if let old = self.routine(saved.id) {
            saved.assignedBy = saved.assignedBy ?? old.assignedBy
            saved.sourceRoutineId = saved.sourceRoutineId ?? old.sourceRoutineId
        } else if client != nil {
            // A routine the trainer creates for a client is assigned by the
            // trainer (the server sets the same), so it can be edited here
            // before the first sync.
            saved.assignedBy = userId
        }
        replaceRoutine(saved)
        let id = saved.id
        enqueue(Op("putRoutine", id), replaces: { $0.type == "putRoutine" && $0.id == id })
        saveRoutines()
        saveOutbox()
        scheduleSync()
        return saved
    }

    /// A routine the server created (a trainer assigning one of theirs to a
    /// client): shown right away, before the next sync brings it.
    func adoptRoutine(_ routine: Routine) {
        guard userId != nil else { return }
        replaceRoutine(routine)
        saveRoutines()
    }

    /// Puts the routines in the order the user chose, on "Ordenar". The order
    /// lives on this phone: the server keeps no position for routines, and the
    /// sync puts updated routines back in their place and new ones at the end.
    func reorderRoutines(_ ids: [String]) {
        guard userId != nil else { return }
        let byId = Dictionary(routines.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var ordered = ids.compactMap { byId[$0] }
        // Anything that arrived meanwhile keeps its place at the end.
        ordered += routines.filter { !ids.contains($0.id) }
        routines = ordered
        saveRoutines()
    }

    func deleteRoutine(_ id: String) {
        guard userId != nil else { return }
        routines.removeAll { $0.id == id }
        enqueue(Op("deleteRoutine", id), replaces: {
            ($0.type == "putRoutine" || $0.type == "deleteRoutine") && $0.id == id
        })
        saveRoutines()
        saveOutbox()
        scheduleSync()
    }

    /// Saves locally. The upload waits for `commitSession` so corrections on
    /// the summary go up together with the session.
    func saveSession(_ session: WorkoutSession) {
        guard userId != nil else { return }
        var session = session
        // Recorded by the trainer for a client (the server sets the same).
        if client != nil && session.recordedBy == nil { session.recordedBy = userId }
        var all = sessions.filter { $0.id != session.id }
        all.insert(session, at: 0)
        all.sort { $0.startedAt > $1.startedAt }
        sessions = all
        let queued = outbox.contains { $0.type == "uploadSession" && $0.id == session.id }
        if !queued { enqueue(Op("uploadSession", session.id, ready: false)) }
        saveSessions()
        saveOutbox()
    }

    /// Drops a finished workout that has not been uploaded yet: every set was
    /// deleted on the summary, and the server only takes sessions with sets.
    func discardSession(_ sessionId: String) {
        guard userId != nil else { return }
        sessions.removeAll { $0.id == sessionId }
        outbox.removeAll { $0.type == "uploadSession" && $0.id == sessionId && !$0.ready }
        saveSessions()
        saveOutbox()
    }

    /// A finished workout can still be corrected on the summary; it is
    /// uploaded once the user taps "Listo".
    func commitSession(_ sessionId: String) {
        guard userId != nil else { return }
        for op in outbox where op.type == "uploadSession" && op.id == sessionId {
            op.ready = true
        }
        saveOutbox()
        scheduleSync(immediately: true)
    }

    /// A correction from Historial, sent with PUT after any pending upload.
    /// Even when the upload is still queued: the server may already have the
    /// session from an upload whose answer never arrived, and then the upload
    /// comes back "duplicate" without the correction.
    func editSession(_ session: WorkoutSession) {
        guard userId != nil, let index = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        var edited = session
        edited.editedAt = Date()
        sessions[index] = edited
        // The date may have changed.
        sessions.sort { $0.startedAt > $1.startedAt }
        let id = session.id
        enqueue(Op("editSession", id), replaces: { $0.type == "editSession" && $0.id == id })
        saveSessions()
        saveOutbox()
        scheduleSync()
    }

    /// Free workouts close in time to `session`, nearest first: the ones it
    /// can be merged with.
    func mergeCandidates(for session: WorkoutSession, limit: Int = 10) -> [WorkoutSession] {
        // For a client, only what the trainer recorded: the rest cannot change.
        let others = sessions.filter { $0.isFree && $0.id != session.id && canChange($0) }
        let sorted = others.sorted {
            abs($0.startedAt.timeIntervalSince(session.startedAt))
                < abs($1.startedAt.timeIntervalSince(session.startedAt))
        }
        return Array(sorted.prefix(limit))
    }

    /// Joins two free workouts into the one that started first; the other
    /// is deleted, on every phone. Returns the joined session.
    @discardableResult
    func mergeSessions(_ a: WorkoutSession, _ b: WorkoutSession) -> WorkoutSession {
        let merged = a.merged(with: b)
        let gone = merged.id == a.id ? b : a
        editSession(merged)
        deleteSession(gone.id)
        return sessions.first { $0.id == merged.id } ?? merged
    }

    /// Deletes a session from Historial, on every phone.
    func deleteSession(_ sessionId: String) {
        guard userId != nil else { return }
        sessions.removeAll { $0.id == sessionId }
        // The upload may already be on its way, so the server is told even
        // when it was still queued; deleting what it never got is harmless.
        enqueue(Op("deleteSession", sessionId), replaces: {
            ["uploadSession", "editSession", "deleteSession"].contains($0.type) && $0.id == sessionId
        })
        saveSessions()
        saveOutbox()
        scheduleSync()
    }

    func toggleFavorite(_ exerciseId: String) {
        // A trainer cannot change a client's favorites.
        guard userId != nil, owner == .me else { return }
        let on = !favoriteIds.contains(exerciseId)
        if on { favoriteIds.insert(exerciseId) } else { favoriteIds.remove(exerciseId) }
        enqueue(Op("favorite", exerciseId, on: on), replaces: { $0.type == "favorite" && $0.id == exerciseId })
        saveFavorites()
        saveOutbox()
        scheduleSync()
    }

    // MARK: - Sync

    private func scheduleSync(immediately: Bool = false) {
        debounceTask?.cancel()
        let delay = immediately ? .zero : debounce
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.sync()
        }
    }

    func sync() async {
        guard userId != nil, !clientGone, clientMovedTo == nil else { return }
        if let running {
            // A change arrived mid-sync: run once more when this one ends.
            again = true
            await running.value
            return
        }
        let task = Task { await syncLoop() }
        running = task
        await task.value
        running = nil
    }

    private func syncLoop() async {
        repeat {
            again = false
            await syncOnce()
        } while again && syncStatus == .idle
    }

    private func syncOnce() async {
        guard let user = userId, !clientGone, clientMovedTo == nil else { return }
        retryTask?.cancel()
        syncStatus = .syncing
        let check: () throws -> Void = { [weak self] in
            if self?.userId != user { throw UserChanged() }
        }

        do {
            if owner == .me {
                try await catalog.pull()
                try check()
            }
            try await pushRoutines(check)
            try await pushSessions(check)
            try await pushSessionChanges(check)
            if owner == .me { try await pushFavorites(check) }
            try await pullRoutines(check)
            try await pullSessions(check)
            if owner == .me { try await pullFavorites(check) }
            syncStatus = .idle
            lastSyncedAt = Date()
            saveCursors()
        } catch is UserChanged {
            return
        } catch is NetworkError {
            syncStatus = .offline
            retryLater()
        } catch let error as ApiError where Self.isClientGone(error) && client != nil {
            if userId != user { return }
            markClientGone()
        } catch let error as ApiError where Self.movedClient(error) != nil && client != nil {
            if userId != user { return }
            markClientMoved(to: Self.movedClient(error)!)
        } catch let error as ApiError where Self.notTrainer(error) && client != nil {
            // Kept as is, without retrying: RepositoryHub pauses the clients.
            if userId != user { return }
            syncStatus = .idle
        } catch let error as ApiError {
            if userId != user { return }
            // 401 here means the session ended; AuthController already reacted.
            syncStatus = error.status == 401 ? .idle : .error
            if error.status != 401 {
                syncIssue = error.message
                retryLater()
            }
        } catch {
            if userId != user { return }
            syncStatus = .error
            retryLater()
        }
    }

    /// The link with this client ended: nothing more goes up or comes down.
    /// Changes still save on this phone, so a workout in progress can end
    /// normally and its sessions be kept elsewhere (`unsyncedSessions`).
    func markClientGone() {
        guard client != nil, userId != nil, !clientGone else { return }
        clientGone = true
        debounceTask?.cancel()
        retryTask?.cancel()
        syncStatus = .idle
        onClientGone?(self)
    }

    /// "Not found" did not mean the link ended (a client without the app
    /// while trainer mode was off, or the list could not confirm it): back
    /// to normal. The next sync (a change, pull to refresh) tries again.
    func clearClientGone() {
        clientGone = false
    }

    /// Sessions recorded on this phone that never reached the server.
    func unsyncedSessions() -> [WorkoutSession] {
        let ids = Set(outbox.filter { $0.type == "uploadSession" }.map(\.id))
        return sessions.filter { ids.contains($0.id) }
    }

    /// A client's route answered that the trainer cannot reach the client.
    static func isClientGone(_ error: ApiError) -> Bool {
        error.status == 404 && error.code == "client_not_found"
    }

    /// 410 client_moved: the client claimed their data into their own
    /// account, now under another id. The new ref, or nil for any other error.
    static func movedClient(_ error: ApiError) -> ClientRef? {
        guard error.status == 410, error.code == "client_moved",
              let id = jsonString(error.details["clientId"]), !id.isEmpty else { return nil }
        return ClientRef(id: id, name: jsonString(error.details["name"]) ?? "")
    }

    /// The trainer cannot use this client's routes anymore (gone or moved):
    /// the error stops the sync instead of being taken as a refusal.
    private static func lostClient(_ error: ApiError) -> Bool {
        isClientGone(error) || movedClient(error) != nil || notTrainer(error)
    }

    /// Trainer mode is off: nothing of a client can be done now, but nothing
    /// queued is wrong either (it goes up when trainer mode is on again).
    private static func notTrainer(_ error: ApiError) -> Bool {
        error.status == 403 && error.code == "not_trainer"
    }

    /// The client moved to `ref` (see `clientMovedTo`). Changes still save on
    /// this phone, so a workout in progress ends normally before they move.
    func markClientMoved(to ref: ClientRef) {
        guard client != nil, userId != nil, clientMovedTo == nil, !clientGone else { return }
        clientMovedTo = ref
        debounceTask?.cancel()
        retryTask?.cancel()
        syncStatus = .idle
        onClientMoved?(self, ref)
    }

    /// Fetches routines and sessions whole: data that joined this account
    /// on the server (a claimed history) may be older than the cursors.
    func refetchAll() async {
        refetchRoutines = true
        refetchSessions = true
        await sync()
    }

    /// Loads this client's copy on this phone to hand it over, without
    /// syncing it: the client already moved to `ref`.
    func markClientMovedQuietly(userId: String, to ref: ClientRef) {
        switchUser(userId)
        // Before the sync switchUser scheduled gets to run.
        clientMovedTo = ref
    }

    /// Takes over the changes `old` could not upload (a client who moved to
    /// this repository's id): the same routines and sessions, same ids, so
    /// they go up here instead.
    func adoptPending(from old: GymRepository) {
        guard userId != nil, old !== self else { return }
        for op in old.outbox where op.type != "favorite" {
            switch op.type {
            case "putRoutine":
                guard let routine = old.routine(op.id) else { continue }
                replaceRoutine(routine)
            case "deleteRoutine":
                routines.removeAll { $0.id == op.id }
            case "uploadSession", "editSession":
                guard let session = old.sessions.first(where: { $0.id == op.id }) else { continue }
                replaceSession(session)
            case "deleteSession":
                sessions.removeAll { $0.id == op.id }
            default:
                continue
            }
            outbox.removeAll { $0.type == op.type && $0.id == op.id }
            outbox.append(Op(op.type, op.id, on: op.on, ready: op.ready))
        }
        saveRoutines()
        saveSessions()
        saveOutbox()
        scheduleSync(immediately: true)
    }

    /// Refusals because of who manages the data.
    private static let refusalMessages: [String: String] = [
        "routine_managed_by_trainer":
            "Tu entrenador administra esta rutina: no puedes cambiarla ni eliminarla. Puedes duplicarla.",
        "routine_not_assigned_by_trainer":
            "Solo puedes cambiar las rutinas que asignaste tú. Quedó como estaba.",
        "session_not_recorded_by_trainer":
            "Solo puedes cambiar los entrenamientos que registraste tú. Quedó como estaba.",
    ]

    /// True when `error` is one of those refusals: the change is undone by
    /// fetching the server's version again, and the user is told why.
    private func refused(_ error: ApiError, routine: Bool) -> Bool {
        guard error.status == 403, let message = Self.refusalMessages[error.code] else { return false }
        if routine { refetchRoutines = true } else { refetchSessions = true }
        onRefused?(message)
        return true
    }

    private func retryLater() {
        retryTask?.cancel()
        let delay = retryEvery
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.sync()
        }
    }

    /// Takes `op` out of the queue and saves the queue right away, so a crash
    /// after a confirmed upload does not resend it (harmless, but wasteful).
    private func done(_ op: Op) {
        outbox.removeAll { $0 === op }
        saveOutbox()
    }

    private func pushRoutines(_ check: () throws -> Void) async throws {
        for op in outbox where op.type == "putRoutine" || op.type == "deleteRoutine" {
            try check()
            if op.type == "deleteRoutine" {
                do {
                    _ = try await api.delete(path("/routines/\(op.id)"))
                } catch let error as ApiError where error.isPermanent && !Self.lostClient(error) {
                    // Already gone or refused for good: nothing to retry.
                    _ = refused(error, routine: true)
                }
                try check()
                done(op)
                continue
            }
            guard let local = routine(op.id) else {
                done(op)
                continue
            }
            do {
                let response = try await api.put(path("/routines/\(op.id)"), body: [
                    "name": local.name,
                    "items": local.items.map { $0.toJSON() },
                    "editedAt": ISODate.string(local.editedAt ?? Date()),
                ] as JSON)
                try check()
                let result = response.body as? JSON ?? [:]
                if jsonBool(result["applied"]) == false, let remote = result["routine"] as? JSON {
                    // Another phone edited it later: keep that version.
                    replaceRoutine(try Routine(json: remote))
                }
            } catch let error as ApiError {
                try check()
                if Self.lostClient(error) {
                    throw error
                } else if error.status == 410 {
                    // Deleted on another phone.
                    routines.removeAll { $0.id == op.id }
                } else if refused(error, routine: true) {
                    // Undone when the routines are fetched again below.
                } else if error.isPermanent {
                    syncIssue = "No se pudo guardar la rutina \"\(local.name)\": \(error.message)"
                } else {
                    throw error
                }
            }
            done(op)
            saveRoutines()
        }
    }

    private func replaceRoutine(_ routine: Routine) {
        if let index = routines.firstIndex(where: { $0.id == routine.id }) {
            routines[index] = routine
        } else {
            routines.append(routine)
        }
    }

    private func pushSessions(_ check: () throws -> Void) async throws {
        let ready = outbox.filter { $0.type == "uploadSession" && $0.ready }
        var i = 0
        while i < ready.count {
            let chunk = Array(ready[i..<min(i + Self.batchSize, ready.count)])
            i += Self.batchSize
            let byId = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let sendable = chunk.filter { byId[$0.id] != nil }
            for op in chunk where byId[op.id] == nil { done(op) }
            if sendable.isEmpty { continue }
            let response = try await api.post(path("/sessions/batch"), body: [
                "sessions": sendable.map { byId[$0.id]!.uploadJSON },
            ] as JSON)
            try check()
            let results = (response.body as? JSON)?["results"] as? [Any] ?? []
            for case let r as JSON in results {
                guard let op = sendable.first(where: { $0.id == jsonString(r["id"]) }) else { continue }
                if jsonString(r["status"]) == "rejected" {
                    let error = r["error"] as? JSON ?? [:]
                    let session = byId[op.id]!
                    let day = Calendar.current.component(.day, from: session.startedAt)
                    let month = Calendar.current.component(.month, from: session.startedAt)
                    syncIssue = "No se pudo guardar el entrenamiento \"\(session.title)\" del "
                        + "\(day)/\(month): \(jsonString(error["message"]) ?? "datos inválidos")"
                }
                done(op)
            }
        }
    }

    private func pushSessionChanges(_ check: () throws -> Void) async throws {
        for op in outbox where op.type == "editSession" || op.type == "deleteSession" {
            try check()
            if op.type == "deleteSession" {
                do {
                    _ = try await api.delete(path("/sessions/\(op.id)"))
                } catch let error as ApiError where error.isPermanent && !Self.lostClient(error) {
                    // Already gone: nothing to retry.
                    _ = refused(error, routine: false)
                }
                try check()
                done(op)
                continue
            }
            guard let local = sessions.first(where: { $0.id == op.id }) else {
                done(op)
                continue
            }
            do {
                let response = try await api.put(path("/sessions/\(op.id)"), body: [
                    "sets": local.sets.map { $0.toJSON() },
                    "editedAt": ISODate.string(local.editedAt ?? Date()),
                    "startedAt": ISODate.string(local.startedAt),
                    "endedAt": ISODate.string(local.endedAt),
                    "title": local.title,
                ] as JSON)
                try check()
                let result = response.body as? JSON ?? [:]
                if jsonBool(result["applied"]) == false, let remote = result["session"] as? JSON {
                    // Another phone corrected it later: keep that version.
                    replaceSession(try WorkoutSession(json: remote))
                }
            } catch let error as ApiError {
                try check()
                if Self.lostClient(error) {
                    throw error
                } else if error.status == 410 {
                    // Deleted on another phone.
                    sessions.removeAll { $0.id == op.id }
                } else if refused(error, routine: false) {
                    // Undone when the sessions are fetched again below.
                } else if error.status == 404 {
                    // The upload was refused, and that was already reported.
                } else if error.isPermanent {
                    syncIssue = "No se pudo corregir el entrenamiento \"\(local.title)\": \(error.message)"
                } else {
                    throw error
                }
            }
            done(op)
            saveSessions()
        }
    }

    private func replaceSession(_ session: WorkoutSession) {
        var all = sessions.filter { $0.id != session.id }
        all.append(session)
        all.sort { $0.startedAt > $1.startedAt }
        sessions = all
    }

    private func pendingSession(_ id: String) -> Bool {
        outbox.contains {
            ["uploadSession", "editSession", "deleteSession"].contains($0.type) && $0.id == id
        }
    }

    private func pushFavorites(_ check: () throws -> Void) async throws {
        for op in outbox where op.type == "favorite" {
            try check()
            do {
                if op.on == true {
                    _ = try await api.put("/favorites/\(op.id)")
                } else {
                    _ = try await api.delete("/favorites/\(op.id)")
                }
            } catch let error as ApiError where error.isPermanent {
                // Unknown exercise or similar: drop it.
            }
            try check()
            done(op)
        }
    }

    private func pendingRoutine(_ id: String) -> Bool {
        outbox.contains { ($0.type == "putRoutine" || $0.type == "deleteRoutine") && $0.id == id }
    }

    private func pullRoutines(_ check: () throws -> Void) async throws {
        if refetchRoutines {
            // From scratch: a refused change goes back to the server's.
            routinesCursor = nil
            refetchRoutines = false
        }
        var query: [String: String] = [:]
        if let routinesCursor { query["since"] = routinesCursor }
        let response = try await api.get(path("/routines"), query: query)
        try check()
        let body = try require(response.body as? JSON, "routines")
        let incoming = (body["routines"] as? [Any] ?? []).compactMap { $0 as? JSON }
        if routinesCursor == nil {
            // First sync on this phone: the server list, plus local routines that
            // have not reached it yet.
            let local = Dictionary(routines.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let incomingIds = Set(incoming.compactMap { jsonString($0["id"]) })
            var merged: [Routine] = []
            for r in incoming {
                let id = jsonString(r["id"]) ?? ""
                if pendingRoutine(id), let mine = local[id] {
                    merged.append(mine)
                } else {
                    merged.append(try Routine(json: r))
                }
            }
            for r in routines where pendingRoutine(r.id) && !incomingIds.contains(r.id) {
                merged.append(r)
            }
            // Routines this phone already had keep the order chosen with
            // "Ordenar"; the rest follow in the server's order.
            let position = Dictionary(routines.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            routines = merged.enumerated().sorted { a, b in
                (position[a.element.id] ?? Int.max, a.offset) < (position[b.element.id] ?? Int.max, b.offset)
            }.map(\.element)
        } else {
            for r in incoming {
                let id = jsonString(r["id"]) ?? ""
                if pendingRoutine(id) { continue } // Local change goes up first.
                if r["deletedAt"] != nil && !(r["deletedAt"] is NSNull) {
                    routines.removeAll { $0.id == id }
                } else {
                    replaceRoutine(try Routine(json: r))
                }
            }
        }
        routinesCursor = try require(jsonString(body["serverTime"]), "serverTime")
        saveRoutines()
    }

    private func pullSessions(_ check: () throws -> Void) async throws {
        if refetchSessions {
            sessionsCursor = nil
            refetchSessions = false
        }
        var since = sessionsCursor ?? "1970-01-01T00:00:00Z"
        var changed = false
        while true {
            let response = try await api.get(path("/sessions/sync"), query: ["since": since])
            try check()
            let body = try require(response.body as? JSON, "sessions")
            var incoming: [WorkoutSession] = []
            var deleted: Set<String> = []
            for case let raw as JSON in body["sessions"] as? [Any] ?? [] {
                let id = jsonString(raw["id"]) ?? ""
                if pendingSession(id) { continue } // Local change goes up first.
                if raw["deletedAt"] != nil && !(raw["deletedAt"] is NSNull) {
                    deleted.insert(id)
                } else {
                    incoming.append(try WorkoutSession(json: raw))
                }
            }
            if !incoming.isEmpty || !deleted.isEmpty {
                let ids = Set(incoming.map(\.id)).union(deleted)
                var all = incoming + sessions.filter { !ids.contains($0.id) }
                all.sort { $0.startedAt > $1.startedAt }
                sessions = all
                changed = true
            }
            since = try require(jsonString(body["serverTime"]), "serverTime")
            if jsonBool(body["hasMore"]) != true { break }
        }
        sessionsCursor = since
        if changed { saveSessions() }
    }

    private func pullFavorites(_ check: () throws -> Void) async throws {
        let response = try await api.get("/favorites")
        try check()
        var server = Set((response.body as? [Any] ?? []).compactMap { $0 as? String })
        // Changes still in the queue win over the server list.
        for op in outbox where op.type == "favorite" {
            if op.on == true { server.insert(op.id) } else { server.remove(op.id) }
        }
        if server != favoriteIds {
            favoriteIds = server
            saveFavorites()
        }
    }
}
