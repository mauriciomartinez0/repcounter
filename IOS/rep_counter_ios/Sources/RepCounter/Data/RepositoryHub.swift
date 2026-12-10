// Every repository in use: the signed-in user's own (`me`) and, for a
// trainer, one per client opened, created the first time a screen needs it.
//
// The hub follows the signed-in user like the repositories did before: on a
// user change `me` switches and the clients' repositories are dropped (their
// copies stay in the trainer's folder until sign out, pending changes
// included, and load again the next time that trainer opens them). Signing
// out deletes everything.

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
    /// Clients' repositories by client id. Not observed: screens get them
    /// while building their body (see `repository(for:)`), and each
    /// repository is observable on its own.
    @ObservationIgnored private var clients: [String: GymRepository] = [:]
    @ObservationIgnored private var userId: String?

    init(api: ApiClient, store: FileLocalStore, catalog: CatalogStore) {
        self.api = api
        self.store = store
        self.catalog = catalog
        me = GymRepository(api: api, store: store, catalog: catalog)
    }

    /// The repository of `client`, or the user's own for nil. A client's is
    /// created (and loaded from this phone, then synced) the first time.
    /// Signed out there is no trainer to act for, so it is `me` (empty).
    func repository(for client: ClientRef?) -> GymRepository {
        guard let client, let userId else { return me }
        if let cached = clients[client.id] { return cached }
        let repo = GymRepository(api: api, store: store, catalog: catalog, owner: .client(client))
        clients[client.id] = repo
        repo.switchUser(userId)
        return repo
    }

    /// Repositories of clients opened since sign in.
    var clientRepositories: [GymRepository] { Array(clients.values) }

    /// Brings a client's data up to date now (pull to refresh, opening the
    /// client again).
    func syncClient(_ client: ClientRef) async {
        await repository(for: client).sync()
    }

    /// Syncs the user's data and every client opened.
    func syncAll() async {
        await me.sync()
        for repo in clientRepositories { await repo.sync() }
    }

    /// Changes not yet on the server, the clients' included.
    var pendingChanges: Int {
        me.pendingChanges + clients.values.reduce(0) { $0 + $1.pendingChanges }
    }

    /// Loads the data of `userId` (nil when signed out).
    func switchUser(_ userId: String?) {
        guard userId != self.userId else { return }
        dropClients()
        self.userId = userId
        me.switchUser(userId)
    }

    /// Deletes this phone's copy of the user's data and of every client,
    /// pending changes included. Used when signing out.
    func discardUserData() {
        for repo in clients.values { repo.discardUserData() }
        clients = [:]
        // The clients' folders are inside the user's.
        me.discardUserData()
    }

    private func dropClients() {
        // Stops their syncs and timers; what they had stays on disk.
        for repo in clients.values { repo.switchUser(nil) }
        clients = [:]
    }
}
