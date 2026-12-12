// Trainer mode, and the trainers of the signed-in user.
//
// A trainer invites clients with a one-time code, sees them in Clientes and
// works on their data through their repositories (RepositoryHub). A client
// accepts the code in Ajustes, or from the link repcounter://invite/{code},
// and from then on the trainer's routines are read-only for them while the
// link lasts.
//
// The lists of clients and trainers are kept on this phone too, so Clientes
// opens without network and the routines of a trainer stay locked offline.

import Foundation
import Observation

/// A client of the signed-in trainer, as GET /trainer/clients lists them.
struct ClientSummary: Identifiable, Hashable {
    let id: String
    let name: String
    let linkedAt: Date?
    let lastSessionAt: Date?
    /// Sessions since Monday, in this phone's time zone.
    let sessionsThisWeek: Int
    /// Created by the trainer for someone without the app ("Sin app"): all
    /// their data is the trainer's to change, until they claim it.
    let managed: Bool

    var ref: ClientRef { ClientRef(id: id, name: name) }

    init(json j: JSON) throws {
        id = try require(jsonString(j["id"]), "id")
        name = jsonString(j["name"]) ?? ""
        linkedAt = ISODate.parse(j["linkedAt"])
        lastSessionAt = ISODate.parse(j["lastSessionAt"])
        sessionsThisWeek = jsonInt(j["sessionsThisWeek"]) ?? 0
        managed = jsonBool(j["managed"]) ?? false
    }

    func toJSON() -> JSON {
        [
            "id": id, "name": name,
            "linkedAt": orNull(linkedAt.map(ISODate.string)),
            "lastSessionAt": orNull(lastSessionAt.map(ISODate.string)),
            "sessionsThisWeek": sessionsThisWeek,
            "managed": managed,
        ]
    }
}

/// A client without the app who claimed their data: `old` is the id the
/// trainer knew, `new` the person's own account.
struct ClientMove: Hashable {
    let old: ClientRef
    let new: ClientRef
}

/// What a claim code holds, as GET /claims/{code} describes it.
struct ClaimPreview {
    let trainerName: String
    let clientName: String
    let sessions: Int
}

/// A trainer of the signed-in user.
struct TrainerLink: Identifiable, Hashable {
    let id: String
    let name: String
    let linkedAt: Date?

    init(id: String, name: String, linkedAt: Date?) {
        self.id = id
        self.name = name
        self.linkedAt = linkedAt
    }

    init(json j: JSON) throws {
        id = try require(jsonString(j["id"]), "id")
        name = jsonString(j["name"]) ?? ""
        linkedAt = ISODate.parse(j["linkedAt"])
    }

    func toJSON() -> JSON {
        ["id": id, "name": name, "linkedAt": orNull(linkedAt.map(ISODate.string))]
    }
}

/// An invitation not used yet. The server keeps only a hash of its code.
struct PendingInvitation: Identifiable, Hashable {
    let id: String
    let createdAt: Date?
    let expiresAt: Date?
}

/// An invitation just created: the only moment its code is known.
struct NewInvitation: Hashable {
    let id: String
    let code: String
    let url: String
    let expiresAt: Date?

    /// "ABCD-EFGH": easier to read aloud and to type.
    var groupedCode: String { TrainerController.grouped(code) }
}

@MainActor
@Observable
final class TrainerController {
    private static let kClients = "trainer.clients."
    private static let kTrainers = "trainer.trainers."
    private static let kPendingCode = "trainer.pendingInvite"

    @ObservationIgnored let api: ApiClient
    @ObservationIgnored let repositories: RepositoryHub
    @ObservationIgnored private let prefs = UserDefaults.standard

    /// A code from a link opened before the app was ready.
    static var launchCode: String?

    private(set) var userId: String?
    /// The trainer's clients; nil until the first answer (or the copy on
    /// this phone).
    private(set) var clients: [ClientSummary]?
    private(set) var loadingClients = false
    /// Why the list could not be refreshed (the copy on screen may be old).
    private(set) var clientsProblem: String?
    /// The user's trainers; nil while unknown (never fetched on this phone).
    private(set) var trainers: [TrainerLink]?
    /// From a repcounter://invite link: waits for sign in, then is offered.
    /// Kept on disk, so it survives the app closing during sign up.
    private(set) var pendingCode: String?
    /// A pending code (invitation or claim) is on screen right now, or the
    /// claim is being used by a registration.
    @ObservationIgnored var offeringCode = false
    /// Clients whose link ended while their data was open here, waiting
    /// until nothing is being recorded for them (see settleGoneClients).
    private(set) var goneClients: [ClientRef] = []
    /// Clients without the app who claimed their data into an account of
    /// their own, waiting like `goneClients` to move to the new id (see
    /// settleMovedClients).
    private(set) var movedClients: [ClientMove] = []
    /// From a repcounter://claim link or a code typed before signing in:
    /// the data a trainer recorded, waiting to be claimed. Kept on disk.
    private(set) var pendingClaim: String?
    /// What the pending claim holds, once asked (for Crear cuenta).
    private(set) var claimPreview: ClaimPreview?
    /// Signed out, the pending claim was already explained once.
    @ObservationIgnored var claimIntroShown = false

    init(api: ApiClient, repositories: RepositoryHub) {
        self.api = api
        self.repositories = repositories
        pendingCode = prefs.string(forKey: Self.kPendingCode)
        pendingClaim = prefs.string(forKey: Self.kPendingClaim)
    }

    private static let kPendingClaim = "trainer.pendingClaim"
    /// A claim code from a link opened before the app was ready.
    static var launchClaim: String?

    func receiveClaimCode(_ code: String, preview: ClaimPreview? = nil) {
        if code != pendingClaim { claimPreview = preview }
        if let preview { claimPreview = preview }
        pendingClaim = code
        claimIntroShown = false
        prefs.set(code, forKey: Self.kPendingClaim)
    }

    /// Claimed, declined, or can never be claimed.
    func clearPendingClaim() {
        pendingClaim = nil
        claimPreview = nil
        prefs.removeObject(forKey: Self.kPendingClaim)
    }

    func receiveInviteCode(_ code: String) {
        pendingCode = code
        prefs.set(code, forKey: Self.kPendingCode)
    }

    /// The invitation was accepted, declined, or can never be accepted.
    func clearPendingCode() {
        pendingCode = nil
        prefs.removeObject(forKey: Self.kPendingCode)
    }

    func isGone(_ client: ClientRef) -> Bool { goneClients.contains(client) }

    /// The server said `client` is not linked anymore.
    func clientGone(_ client: ClientRef) {
        // A client without the app (or one whose kind is not known yet) is
        // only gone if the server's list confirms it: "not found" also means
        // trainer mode is off, and their copy must not be discarded then.
        if clients == nil || isManaged(client) {
            Task { await confirmGone(client) }
            return
        }
        markGone(client)
    }

    private func markGone(_ client: ClientRef) {
        if !goneClients.contains(client) { goneClients.append(client) }
        clientUnlinked(client)
    }

    private func confirmGone(_ client: ClientRef) async {
        guard let user = userId else { return }
        let listed = await refreshClients()
        guard userId == user else { return }
        if listed && self.client(client.id) == nil {
            markGone(client)
        } else {
            // Still listed, offline, or not a trainer now: paused, not gone.
            repositories.reviveClient(client)
        }
    }

    /// Its data was kept or discarded and the copy deleted.
    func clientSettled(_ client: ClientRef) {
        goneClients.removeAll { $0 == client }
    }

    func isMoving(_ client: ClientRef) -> Bool { movedClients.contains { $0.old == client } }

    /// The server said `old` now lives under `new` (410 client_moved).
    func clientMoved(_ old: ClientRef, to new: ClientRef) {
        guard !movedClients.contains(where: { $0.old == old }) else { return }
        let name = new.name.isEmpty ? old.name : new.name
        movedClients.append(ClientMove(old: old, new: ClientRef(id: new.id, name: name)))
        clientUnlinked(old)
    }

    /// Its pending changes went to the new id.
    func clientMoveSettled(_ old: ClientRef) {
        movedClients.removeAll { $0.old == old }
    }

    // MARK: - User

    /// Loads the lists kept for `userId` (nil when signed out, which forgets
    /// the previous user's).
    func switchUser(_ userId: String?) {
        guard userId != self.userId else { return }
        if userId == nil, let old = self.userId {
            prefs.removeObject(forKey: Self.kClients + old)
            prefs.removeObject(forKey: Self.kTrainers + old)
        }
        self.userId = userId
        clientsProblem = nil
        clients = nil
        trainers = nil
        goneClients = []
        movedClients = []
        guard let userId else { return }
        clients = readList(Self.kClients + userId)?.compactMap { try? ClientSummary(json: $0) }
        trainers = readList(Self.kTrainers + userId)?.compactMap { try? TrainerLink(json: $0) }
    }

    private func readList(_ key: String) -> [JSON]? {
        guard let raw = prefs.string(forKey: key), let data = raw.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [JSON]
    }

    private func writeList(_ key: String, _ list: [JSON]) {
        guard let data = try? JSONSerialization.data(withJSONObject: list) else { return }
        prefs.set(String(data: data, encoding: .utf8), forKey: key)
    }

    private func setClients(_ list: [ClientSummary]) {
        clients = list
        if let userId { writeList(Self.kClients + userId, list.map { $0.toJSON() }) }
    }

    private func setTrainers(_ list: [TrainerLink]) {
        trainers = list
        if let userId { writeList(Self.kTrainers + userId, list.map { $0.toJSON() }) }
    }

    // MARK: - Trainer mode

    /// PATCH /me. Turning it off ends every link and invitation on the
    /// server, so the clients' copies on this phone go too.
    func setTrainerMode(_ on: Bool, auth: AuthController) async throws {
        let response = try await api.send("PATCH", "/me", body: ["isTrainer": on])
        let body = response.body as? JSON
        if let json = (body?["user"] as? JSON) ?? body, let profile = try? UserProfile(json: json) {
            auth.apply(profile)
        } else {
            await auth.refreshProfile()
        }
        if !on {
            // Clients without the app stay (the server keeps them too) and
            // come back when trainer mode is on again.
            // Only the copies of clients known to have the app go; anything
            // else (without the app, or unknown) stays on this phone.
            let invited = (clients ?? []).filter { !$0.managed }
            repositories.forgetClients(Set(invited.map(\.id)))
            setClients((clients ?? []).filter(\.managed))
            goneClients = []
        }
    }

    // MARK: - Clients

    var tzQuery: [String: String] { ["tz": TimeZone.current.identifier] }

    /// True when the server's list arrived.
    @discardableResult
    func refreshClients() async -> Bool {
        guard let user = userId else { return false }
        loadingClients = true
        defer { loadingClients = false }
        do {
            let response = try await api.get("/trainer/clients", query: tzQuery)
            // Signed out or in as someone else meanwhile.
            guard userId == user else { return false }
            let list = (response.body as? [Any] ?? []).compactMap { ($0 as? JSON).flatMap { try? ClientSummary(json: $0) } }
            setClients(list)
            clientsProblem = nil
            repositories.relink(list.map(\.id))
            return true
        } catch {
            guard userId == user else { return false }
            clientsProblem = Self.message(error)
            return false
        }
    }

    func client(_ id: String) -> ClientSummary? { clients?.first { $0.id == id } }

    /// A client without the app, created by the trainer.
    func isManaged(_ client: ClientRef) -> Bool { self.client(client.id)?.managed == true }

    private func upsert(_ summary: ClientSummary) {
        var list = clients ?? []
        if let index = list.firstIndex(where: { $0.id == summary.id }) {
            list[index] = summary
        } else {
            list.insert(summary, at: 0)
        }
        setClients(list)
    }

    /// The link with `client` ended on the server: out of the list (the hub
    /// already deleted the copy of the client's data).
    func clientUnlinked(_ client: ClientRef) {
        guard let clients, clients.contains(where: { $0.id == client.id }) else { return }
        setClients(clients.filter { $0.id != client.id })
    }

    /// Ends the link with `client`. The client keeps everything.
    func unlink(_ client: ClientRef) async throws {
        _ = try await api.delete("/trainer/clients/\(client.id)")
        repositories.forgetClient(client)
        clientUnlinked(client)
    }

    /// Copies `template`, one of the trainer's routines, into the client's
    /// account. Returns the copy, already in the client's repository.
    func assign(_ template: Routine, to client: ClientRef) async throws -> Routine {
        // The template must be on the server first.
        if repositories.me.pendingChanges > 0 { await repositories.me.sync() }
        let id = newId()
        let path = "/trainer/clients/\(client.id)/routines/assign"
        let body: JSON = ["templateId": template.id, "newId": id]
        let response: ApiResponse
        do {
            response = try await api.post(path, body: body)
        } catch is NetworkError {
            // The same id again: if the first one arrived, this returns it.
            response = try await api.post(path, body: body)
        }
        let routine = try Routine(json: try require(response.body as? JSON, "routine"))
        let repo = repositories.repository(for: client)
        repo.adoptRoutine(routine)
        Task { await repo.sync() }
        return routine
    }

    // MARK: - Clients without the app

    /// POST /trainer/clients: someone the trainer records workouts for who
    /// does not use the app. Online only.
    func createClient(name: String) async throws -> ClientSummary {
        let id = newId()
        let body: JSON = ["id": id, "name": name]
        let response: ApiResponse
        do {
            response = try await api.post("/trainer/clients", body: body)
        } catch is NetworkError {
            // The same id again: if the first one arrived, this returns it.
            response = try await api.post("/trainer/clients", body: body)
        }
        let summary = try ClientSummary(json: try require(response.body as? JSON, "client"))
        repositories.relink([summary.id])
        upsert(summary)
        return summary
    }

    func renameClient(_ client: ClientRef, to name: String) async throws -> ClientSummary {
        let response = try await api.send("PATCH", "/trainer/clients/\(client.id)", body: ["name": name])
        let summary = try ClientSummary(json: try require(response.body as? JSON, "client"))
        upsert(summary)
        return summary
    }

    /// Deletes a client without the app and all their history, on the
    /// server and on this phone. Nothing to keep: it is on purpose.
    func deleteClient(_ client: ClientRef) async throws {
        _ = try await api.delete("/trainer/clients/\(client.id)")
        repositories.forgetClient(client)
        clientUnlinked(client)
    }

    /// A one-time code for the person to claim their data with.
    func createClaimCode(for client: ClientRef) async throws -> NewInvitation {
        let response = try await api.post("/trainer/clients/\(client.id)/claim-code")
        let j = try require(response.body as? JSON, "claim")
        let code = try require(jsonString(j["code"]), "code")
        return NewInvitation(
            id: "", code: code,
            url: jsonString(j["url"]) ?? "repcounter://claim/\(code)",
            expiresAt: ISODate.parse(j["expiresAt"])
        )
    }

    /// Hands an error of a client's route to the hub when the client is
    /// gone or moved. True if it was one of those.
    func handleClientLost(_ error: Error, _ client: ClientRef) -> Bool {
        guard let error = error as? ApiError else { return false }
        if let moved = GymRepository.movedClient(error) {
            repositories.clientMoved(client, to: moved)
            return true
        }
        if GymRepository.isClientGone(error) {
            repositories.clientGone(client)
            return true
        }
        return false
    }

    // MARK: - Claims (the person)

    /// Who recorded what, before claiming it. Works signed out.
    func previewClaim(_ code: String) async throws -> ClaimPreview {
        let response = try await api.get("/claims/\(Self.normalized(code))", auth: false)
        let j = try require(response.body as? JSON, "claim")
        let preview = ClaimPreview(
            trainerName: jsonString((j["trainer"] as? JSON)?["name"]) ?? "Tu entrenador",
            clientName: jsonString((j["client"] as? JSON)?["name"]) ?? "",
            sessions: jsonInt(j["sessions"]) ?? 0
        )
        if Self.normalized(code) == pendingClaim.map(Self.normalized) { claimPreview = preview }
        return preview
    }

    /// Merges the claimed data into the signed-in account.
    func acceptClaim(_ code: String) async throws {
        _ = try await api.post("/claims/\(Self.normalized(code))/accept")
        await refreshTrainers()
    }

    // MARK: - Invitations (trainer)

    func createInvitation() async throws -> NewInvitation {
        let response = try await api.post("/trainer/invitations")
        let j = try require(response.body as? JSON, "invitation")
        let code = try require(jsonString(j["code"]), "code")
        return NewInvitation(
            id: jsonString(j["id"]) ?? "",
            code: code,
            url: jsonString(j["url"]) ?? "repcounter://invite/\(code)",
            expiresAt: ISODate.parse(j["expiresAt"])
        )
    }

    func pendingInvitations() async throws -> [PendingInvitation] {
        let response = try await api.get("/trainer/invitations")
        return (response.body as? [Any] ?? []).compactMap {
            guard let j = $0 as? JSON, let id = jsonString(j["id"]) else { return nil }
            return PendingInvitation(id: id, createdAt: ISODate.parse(j["createdAt"]),
                                     expiresAt: ISODate.parse(j["expiresAt"]))
        }
    }

    func revokeInvitation(_ id: String) async throws {
        _ = try await api.delete("/trainer/invitations/\(id)")
    }

    // MARK: - Trainers (client)

    func refreshTrainers() async {
        guard let user = userId else { return }
        do {
            let response = try await api.get("/me/trainers")
            guard userId == user else { return }
            setTrainers((response.body as? [Any] ?? []).compactMap {
                ($0 as? JSON).flatMap { try? TrainerLink(json: $0) }
            })
        } catch {
            // Offline: the copy on this phone stays.
        }
    }

    /// Who sent the invitation, before accepting it.
    func previewInvitation(_ code: String) async throws -> TrainerLink {
        let response = try await api.get("/invitations/\(Self.normalized(code))")
        let trainer = try require((response.body as? JSON)?["trainer"] as? JSON, "trainer")
        return try TrainerLink(json: trainer)
    }

    func acceptInvitation(_ code: String) async throws -> TrainerLink {
        let response = try await api.post("/invitations/\(Self.normalized(code))/accept")
        let trainer = try TrainerLink(json: try require((response.body as? JSON)?["trainer"] as? JSON, "trainer"))
        await refreshTrainers()
        if trainers?.contains(where: { $0.id == trainer.id }) != true {
            setTrainers((trainers ?? []) + [trainer])
        }
        return trainer
    }

    func unlinkTrainer(_ trainer: TrainerLink) async throws {
        _ = try await api.delete("/me/trainers/\(trainer.id)")
        setTrainers((trainers ?? []).filter { $0.id != trainer.id })
        // Its routines can be edited now; the server agrees from now on.
        await repositories.me.sync()
    }

    // MARK: - Who manages what

    /// Whether `routine` can be edited and deleted from `repo`'s account.
    ///
    /// A trainer acting for a client: only the routines the trainer assigned.
    /// The user: not the routines of a trainer still linked (and, while the
    /// trainers are unknown, of any trainer).
    func canManage(_ routine: Routine, in repo: GymRepository) -> Bool {
        if repo.client != nil {
            return routine.assignedBy != nil && routine.assignedBy == repo.userId
        }
        guard let by = routine.assignedBy else { return true }
        guard let trainers else { return false }
        return !trainers.contains { $0.id == by }
    }

    /// The user's routine comes from a trainer who still manages it.
    func isFromTrainer(_ routine: Routine, in repo: GymRepository) -> Bool {
        repo.client == nil && !canManage(routine, in: repo)
    }

    // MARK: - Codes and messages

    /// What the user typed, as the server reads it: letters and digits only.
    nonisolated static func normalized(_ code: String) -> String {
        String(code.uppercased().filter { $0.isLetter || $0.isNumber })
    }

    nonisolated static func grouped(_ code: String) -> String {
        let clean = normalized(code)
        guard clean.count > 4 else { return clean }
        return "\(clean.prefix(4))-\(clean.dropFirst(4))"
    }

    /// The code of a repcounter://invite/{code} link, or nil.
    nonisolated static func inviteCode(from url: URL) -> String? {
        linkCode(url, host: "invite")
    }

    /// The code of a repcounter://claim/{code} link, or nil.
    nonisolated static func claimCode(from url: URL) -> String? {
        linkCode(url, host: "claim")
    }

    private nonisolated static func linkCode(_ url: URL, host: String) -> String? {
        guard url.scheme?.lowercased() == "repcounter", url.host?.lowercased() == host else { return nil }
        let code = normalized(url.pathComponents.filter { $0 != "/" }.first ?? "")
        return code.isEmpty ? nil : code
    }

    /// A Spanish message for what went wrong.
    nonisolated static func message(_ error: Error) -> String {
        if let error = error as? NetworkError { return error.message }
        guard let error = error as? ApiError else { return "No se pudo completar la acción." }
        switch error.code {
        case "invitation_not_found": return "Ese código no existe. Revisa que esté bien escrito."
        case "invitation_expired": return "Ese código ya venció. Pide uno nuevo a tu entrenador."
        case "invitation_used": return "Ese código ya se usó. Pide uno nuevo a tu entrenador."
        case "own_invitation": return "Ese código es tuyo. Compártelo con la persona que vas a entrenar."
        case "not_trainer": return "Activa el modo entrenador en Ajustes."
        case "client_not_found": return "Ya no entrenas a esta persona: terminó el vínculo."
        case "routine_deleted": return "Esa rutina ya se asignó y el cliente la eliminó."
        case "id_conflict": return "No se pudo asignar la rutina. Intenta de nuevo."
        case "claim_not_found": return "Ese código no existe. Revisa que esté bien escrito."
        case "claim_expired": return "Ese código ya venció. Pide uno nuevo a tu entrenador."
        case "claim_used": return "Ese código ya se usó. Si ya creaste tu cuenta, inicia sesión."
        case "own_claim": return "Ese código es para tu cliente. Compártelo con esa persona."
        case "client_not_managed": return "Esta persona ya usa la app: su cuenta es suya."
        case "client_moved":
            return "Esta persona ya tiene la app; su historial ahora está en su cuenta."
        case "email_taken":
            return "Ya existe una cuenta con ese correo. Inicia sesión y usa el código desde ahí."
        default:
            if error.status == 404 {
                return "No se encontró. Sincroniza en Ajustes e intenta de nuevo."
            }
            return error.message
        }
    }
}

extension GymRepository {
    /// Whether `session` can be corrected or deleted from this account. A
    /// trainer acting for a client: only the sessions the trainer recorded.
    func canChange(_ session: WorkoutSession) -> Bool {
        client == nil || session.recordedBy == userId
    }
}
