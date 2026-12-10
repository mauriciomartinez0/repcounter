// The exercise catalog, shared by every account on this phone: the copy that
// ships with the app until the first download, then whatever GET /exercises
// says (with its ETag, so an unchanged catalog costs a 304). Also how each
// machine is loaded in the user's gym, which is about the gym, not the
// account.
//
// The signed-in user's repository downloads it at the start of each sync;
// the repositories of a trainer's clients only read it.

import Foundation
import Observation

@MainActor
@Observable
final class CatalogStore {
    private static let catalogFile = "catalog.json"
    private static let kLoads = "settings.machineLoad"

    @ObservationIgnored let api: ApiClient
    @ObservationIgnored let store: FileLocalStore

    /// The catalog with the load chosen on this phone applied (see
    /// `setLoad`). Everything reads this one.
    private(set) var exercises: [Exercise] = seedExercises
    /// The catalog as the server sends it.
    @ObservationIgnored private var catalog: [Exercise] = seedExercises
    /// Stack or plates per exercise id, where the gym differs from the
    /// catalog. Kept on the phone: it is about the gym, not the account.
    @ObservationIgnored private var loads: [String: MachineLoad] = CatalogStore.readLoads()
    @ObservationIgnored private var etag: String?

    init(api: ApiClient, store: FileLocalStore) {
        self.api = api
        self.store = store
        setCatalog(seedExercises)
    }

    /// The last catalog downloaded, if any.
    func load() {
        guard let raw = store.read(Self.catalogFile), let data = raw.data(using: .utf8),
              let saved = (try? JSONSerialization.jsonObject(with: data)) as? JSON,
              let list = saved["exercises"] as? [Any]
        else { return }
        let parsed = list.compactMap { ($0 as? JSON).flatMap { try? Exercise(json: $0) } }
        if !parsed.isEmpty {
            etag = jsonString(saved["etag"])
            setCatalog(parsed)
        }
    }

    func exercise(_ id: String) -> Exercise? { exercises.first { $0.id == id } }

    // MARK: - Machine load

    private static func readLoads() -> [String: MachineLoad] {
        let raw = UserDefaults.standard.dictionary(forKey: kLoads) as? [String: String] ?? [:]
        return raw.compactMapValues(MachineLoad.init(rawValue:))
    }

    private func setCatalog(_ list: [Exercise]) {
        catalog = list
        exercises = list.map { e in loads[e.id].map(e.withLoad) ?? e }
    }

    /// Says how the machine of this exercise is loaded in the user's gym.
    /// Choosing what the catalog already says clears the change.
    func setLoad(_ load: MachineLoad, for exerciseId: String) {
        guard let original = catalog.first(where: { $0.id == exerciseId }), original.canChooseLoad else { return }
        loads[exerciseId] = load == original.load ? nil : load
        UserDefaults.standard.set(loads.mapValues(\.rawValue), forKey: Self.kLoads)
        setCatalog(catalog)
    }

    // MARK: - Sync

    /// Downloads the catalog if it changed. Throws like the rest of a sync,
    /// so an offline phone stops there.
    func pull() async throws {
        var headers: [String: String] = [:]
        if let etag { headers["If-None-Match"] = "\"\(etag)\"" }
        let response = try await api.get("/exercises", headers: headers, auth: false)
        if response.status == 304 { return }
        let body = try require(response.body as? JSON, "catalog")
        let list = try require(body["exercises"] as? [Any], "exercises")
        let parsed = try list.map { try Exercise(json: try require($0 as? JSON, "exercise")) }
        etag = jsonString(body["version"])
        setCatalog(parsed)
        guard let data = try? JSONSerialization.data(withJSONObject: ["etag": orNull(etag), "exercises": list]),
              let text = String(data: data, encoding: .utf8)
        else { return }
        store.write(Self.catalogFile, text)
    }
}
