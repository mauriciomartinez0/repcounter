// Every repository in use: the signed-in user's own (`me`) and, for a
// trainer, one per client.
//
// A client's repository is created the first time a screen needs it, and on
// sign in for every client whose copy on this phone still has changes the
// server does not have (a workout recorded offline, say): those must go up,
// and count in the warning before signing out, even if the trainer never
// opens that client again.
//
// The hub follows the signed-in user: on a user change `me` switches and the
// clients' repositories are dropped (their copies stay in the trainer's
// folder until sign out, and load again on the next sign in). Signing out
// deletes everything.

import Foundation
import Observation

@MainActor
@Observable
final class RepositoryHub {
    @ObservationIgnored let api: ApiClient
    @ObservationIgnored let store: FileLocalStore
    @ObservationIgnored let catalog: CatalogStore

    /// The signed-in user's data.
    let me: GymRepository
    /// The signed-in user. Observed, so a client's screen built while signed
    /// out picks up the real repository once someone signs in.
    private(set) var userId: String?
    /// Clients' repositories by client id. Not observed: screens get them
    /// while building their body (see `repository(for:)`), and each
    /// repository is observable on its own.
    @ObservationIgnored private var clients: [String: GymRepository] = [:]
    /// Empty stand-ins for clients asked for while signed out, or no longer
    /// linked.
    @ObservationIgnored private var placeholders: [String: GymRepository] = [:]
    /// Clients the trainer lost access to since sign in. A screen still
    /// asking for one gets an empty stand-in instead of a repository that
    /// would only hear "not found" again.
    @ObservationIgnored private var unlinked: Set<String> = []
    /// The user is not a trainer right now (trainer mode off): the server
    /// answers no client route, so no client's repository opens or syncs.
    /// Their copies (clients without the app, with what is pending) stay on
    /// this phone until trainer mode is on again.
    @ObservationIgnored private(set) var clientsPaused = false
    /// Clients revived and synced again in the last minute (see reviveClient).
    @ObservationIgnored private var revivedRecently: Set<String> = []

    /// A client's link ended (on the client's side, or from another phone).
    /// The client's repository stopped syncing but keeps its copy until
    /// `forgetClient`, once nothing is being recorded for the client and its
    /// unsent sessions were kept or discarded.
    @ObservationIgnored var onClientGone: ((ClientRef) -> Void)?
    /// A client without the app claimed their data into their own account,
    /// now under another id (old ref, new ref). Their repository stopped
    /// syncing; `moveClient` carries what is pending to the new id.
    @ObservationIgnored var onClientMoved: ((ClientRef, ClientRef) -> Void)?
    /// The server refused a change because of who manages it; the message
    /// says why (see GymRepository.onRefused).
    @ObservationIgnored var onRefused: ((String) -> Void)?

    init(api: ApiClient, store: FileLocalStore, catalog: CatalogStore) {
        self.api = api
        self.store = store
        self.catalog = catalog
        me = GymRepository(api: api, store: store, catalog: catalog)
        me.onRefused = { [weak self] in self?.onRefused?($0) }
    }

    /// The repository of `client`, or the user's own for nil. A client's is
    /// created (loaded from this phone, then synced) the first time.
    ///
    /// Never the user's own for a client: signed out there is no trainer to
    /// act for, and the client gets an empty repository that saves nothing.
    func repository(for client: ClientRef?) -> GymRepository {
        guard let client else { return me }
        // Also a client just gone: its screens keep the same repository.
        if userId != nil, let cached = clients[client.id] { return cached }
        guard let userId, !unlinked.contains(client.id), !clientsPaused else {
            if let placeholder = placeholders[client.id] { return placeholder }
            let placeholder = GymRepository(api: api, store: store, catalog: catalog, owner: .client(client))
            placeholders[client.id] = placeholder
            return placeholder
        }
        return open(client, userId: userId)
    }

    private func open(_ client: ClientRef, userId: String) -> GymRepository {
        let repo = GymRepository(api: api, store: store, catalog: catalog, owner: .client(client))
        repo.onRefused = { [weak self] in self?.onRefused?($0) }
        repo.onClientGone = { [weak self] repo in
            guard let ref = repo.client else { return }
            self?.onClientGone?(ref)
        }
        repo.onClientMoved = { [weak self] repo, to in
            guard let ref = repo.client else { return }
            self?.onClientMoved?(ref, to)
        }
        clients[client.id] = repo
        repo.switchUser(userId)
        return repo
    }

    /// The server answered that `client` is not linked anymore (outside a
    /// sync, e.g. assigning a routine): same as when a sync finds out.
    func clientGone(_ client: ClientRef) {
        if let repo = clients[client.id] {
            repo.markClientGone()
        } else {
            onClientGone?(client)
        }
    }

    /// The server answered that `client` moved to `to` (outside a sync).
    func clientMoved(_ client: ClientRef, to: ClientRef) {
        if let repo = clients[client.id] {
            repo.markClientMoved(to: to)
        } else {
            onClientMoved?(client, to)
        }
    }

    /// `old` now lives under `new`'s id: the changes this phone could not
    /// upload for `old` go to `new`'s repository (session and routine ids
    /// stay the same on the server), and `old`'s copy is deleted.
    func moveClient(_ old: ClientRef, to new: ClientRef) {
        guard let userId else { return }
        unlinked.remove(new.id)
        placeholders.removeValue(forKey: new.id)
        let source: GymRepository
        if let repo = clients[old.id] {
            source = repo
        } else {
            // Not open: its copy on this phone, if any, still has its changes.
            source = GymRepository(api: api, store: store, catalog: catalog, owner: .client(old))
            source.markClientMovedQuietly(userId: userId, to: new)
        }
        let target = clients[new.id] ?? open(new, userId: userId)
        if source.pendingChanges > 0 { target.adoptPending(from: source) }
        forgetClient(old)
        source.discardUserData()
        // A copy of the new id kept from before may predate what moved in.
        Task { await target.refetchAll() }
    }

    /// Follows whether `userId` is a trainer. Off: every client's
    /// repository stops (its copy stays on disk). On again: the clients with
    /// changes waiting open and sync. Before that user's data is loaded, it
    /// only takes note.
    func setClientsPaused(_ paused: Bool, for userId: String?) {
        guard paused != clientsPaused else { return }
        clientsPaused = paused
        guard let userId, userId == self.userId else { return }
        if paused {
            dropClients()
        } else {
            placeholders = [:]
            openClientsWithPendingChanges(userId)
        }
    }

    /// The server said "not found" for a client this phone still knows as
    /// one of the trainer's (a client without the app): not gone after all.
    /// Its repository closes, keeping its copy, and opens again from disk
    /// the next time it is asked for.
    func reviveClient(_ client: ClientRef) {
        unlinked.remove(client.id)
        placeholders.removeValue(forKey: client.id)
        guard let repo = clients[client.id] else { return }
        if clientsPaused {
            clients.removeValue(forKey: client.id)
            repo.switchUser(nil)
        } else {
            // Same instance: screens that hold it keep saving to it. One
            // sync now, so what waits goes up without another change.
            // At most once a minute: a server that keeps answering "not
            // found" while listing the client must not loop.
            repo.clearClientGone()
            guard !revivedRecently.contains(client.id) else { return }
            revivedRecently.insert(client.id)
            Task { [weak self] in
                await repo.sync()
                try? await Task.sleep(for: .seconds(60))
                self?.revivedRecently.remove(client.id)
            }
        }
    }

    /// The link with `client` ended: deletes this phone's copy of the
    /// client's data, pending changes included (the server would refuse
    /// them), and stops asking the server about the client.
    func forgetClient(_ client: ClientRef) {
        if let repo = clients.removeValue(forKey: client.id) {
            repo.discardUserData()
        } else if let userId {
            store.deleteAll("users/\(userId)/clients/\(client.id)")
        }
        unlinked.insert(client.id)
    }

    /// Links ended (trainer mode turned off): deletes the copies of these
    /// clients, the ones known to have the app. Any other copy (a client
    /// without the app, or one whose kind is unknown) stays.
    func forgetClients(_ ids: Set<String>) {
        for id in ids { forgetClient(ClientRef(id: id, name: "")) }
    }

    /// Every link ended: deletes the copies of all the clients.
    func forgetAllClients() {
        for repo in clients.values { repo.discardUserData() }
        unlinked.formUnion(clients.keys)
        clients = [:]
        if let userId { store.deleteAll("users/\(userId)/clients") }
    }

    /// Clients linked again (a new invitation accepted): their screens can
    /// load them as usual.
    func relink(_ ids: [String]) {
        for id in ids where unlinked.contains(id) {
            unlinked.remove(id)
            placeholders.removeValue(forKey: id)
        }
    }

    /// Changes of `client` not yet on the server.
    func pendingChanges(of client: ClientRef) -> Int {
        clients[client.id]?.pendingChanges ?? 0
    }

    /// Repositories of the clients open since sign in.
    var clientRepositories: [GymRepository] { Array(clients.values) }

    /// Brings a client's data up to date now (pull to refresh, opening the
    /// client again).
    func syncClient(_ client: ClientRef) async {
        await repository(for: client).sync()
    }

    /// Syncs the user's data and every client open.
    func syncAll() async {
        await me.sync()
        for repo in clientRepositories { await repo.sync() }
    }

    /// Changes not yet on the server, the clients' included.
    var pendingChanges: Int {
        me.pendingChanges + clients.values.reduce(0) { $0 + $1.pendingChanges } + pausedPendingChanges
    }

    /// Trainer mode off: what waits in the copies of clients without the
    /// app, which no repository holds now (signing out would delete it).
    private var pausedPendingChanges: Int {
        guard clientsPaused, let userId else { return 0 }
        let base = "users/\(userId)/clients"
        return store.folders(base).reduce(0) { sum, id in
            sum + ((readJSON("\(base)/\(id)/outbox.json") as? [Any])?.count ?? 0)
        }
    }

    /// Loads the data of `userId` (nil when signed out).
    func switchUser(_ userId: String?) {
        guard userId != self.userId else { return }
        dropClients()
        self.userId = userId
        me.switchUser(userId)
        if let userId { openClientsWithPendingChanges(userId) }
    }

    /// Opens every client whose copy on this phone has changes waiting, so
    /// they sync and count as pending.
    private func openClientsWithPendingChanges(_ userId: String) {
        let base = "users/\(userId)/clients"
        guard !clientsPaused else { return }
        for id in store.folders(base) {
            let folder = "\(base)/\(id)"
            guard let outbox = readJSON("\(folder)/outbox.json") as? [Any], !outbox.isEmpty else { continue }
            let saved = readJSON("\(folder)/\(GymRepository.clientFile).json") as? JSON
            let name = saved.flatMap { jsonString($0["name"]) } ?? ""
            _ = open(ClientRef(id: id, name: name), userId: userId)
        }
    }

    private func readJSON(_ name: String) -> Any? {
        guard let raw = store.read(name), let data = raw.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    /// Deletes this phone's copy of the user's data and of every client,
    /// pending changes included. Used when signing out.
    func discardUserData() {
        for repo in clients.values { repo.discardUserData() }
        clients = [:]
        placeholders = [:]
        unlinked = []
        // The clients' folders are inside the user's. From here on nothing
        // can be created in them while the sign out finishes.
        me.discardUserData()
        userId = nil
    }

    private func dropClients() {
        // Stops their syncs and timers; what they had stays on disk.
        for repo in clients.values { repo.switchUser(nil) }
        clients = [:]
        placeholders = [:]
        unlinked = []
    }
}
