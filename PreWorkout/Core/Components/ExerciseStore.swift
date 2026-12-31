import Foundation
import Observation

/// The shared exercise library (`GET /api/exercises`), loaded once and kept in
/// memory for names, filters and pickers.
@MainActor
@Observable
final class ExerciseStore {
    private(set) var all: [Exercise] = []
    private(set) var byId: [String: Exercise] = [:]
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var loaded = false

    /// Datasets the user switched off (stored as "off" so new datasets show up on).
    private(set) var hiddenDatasets: Set<String> {
        didSet { UserDefaults.standard.set(Array(hiddenDatasets).sorted(), forKey: Self.hiddenKey) }
    }

    /// Exercises this account hid from the live workout picker (synced with the server).
    private(set) var hiddenIds: Set<String> {
        didSet { UserDefaults.standard.set(Array(hiddenIds).sorted(), forKey: Self.hiddenIdsKey) }
    }

    private static let hiddenKey = "preworkout.exercises.hiddenDatasets"
    private static let hiddenIdsKey = "preworkout.exercises.hiddenIds"
    private let api: APIClient
    /// Changes on `reset`: answers to requests of the previous account are ignored.
    private var generation = 0
    /// Person whose server-stored collections were already applied (once per load).
    private var collectionsAppliedPerson: String?
    /// Serialized persist chain for dataset toggles.
    private var collectionsPersistTail: Task<Void, Never>?
    /// Local hidden set last known to match the server (revert target on refusal).
    private var lastPersistedHidden: Set<String> = []

    init(api: APIClient = .shared) {
        self.api = api
        hiddenDatasets = Set(UserDefaults.standard.stringArray(forKey: Self.hiddenKey) ?? [])
        hiddenIds = Set(UserDefaults.standard.stringArray(forKey: Self.hiddenIdsKey) ?? [])
        lastPersistedHidden = hiddenDatasets
    }

    // MARK: Hidden exercises

    func isHidden(_ id: String) -> Bool { hiddenIds.contains(id) }

    /// Hides or shows an exercise for this account. Updates the list right away and
    /// puts it back if the server refuses.
    func setHidden(_ id: String, hidden: Bool) async throws {
        let current = generation
        let wasHidden = hiddenIds.contains(id)
        if hidden { hiddenIds.insert(id) } else { hiddenIds.remove(id) }
        do {
            try await api.setExerciseHidden(id, hidden: hidden)
        } catch {
            if current == generation {
                if wasHidden { hiddenIds.insert(id) } else { hiddenIds.remove(id) }
            }
            throw error
        }
    }

    private func loadHidden() async {
        let current = generation
        if let ids = try? await api.hiddenExerciseIds(), current == generation { hiddenIds = Set(ids) }
    }

    // MARK: Datasets

    /// Exercises of the switched-on datasets (lists and pickers use this).
    var enabled: [Exercise] { hiddenDatasets.isEmpty ? all : all.filter(isEnabled) }

    func isEnabledDataset(_ key: String) -> Bool { !hiddenDatasets.contains(key) }

    func isEnabled(_ exercise: Exercise) -> Bool { !hiddenDatasets.contains(ExerciseDataset.key(of: exercise)) }

    /// Datasets present in the library, with how many exercises each has.
    var datasets: [DatasetCount] {
        var counts: [String: Int] = [:]
        for e in all { counts[ExerciseDataset.key(of: e), default: 0] += 1 }
        return counts.keys
            .map { DatasetCount(dataset: ExerciseDataset(key: $0), count: counts[$0] ?? 0) }
            .sorted { $0.dataset.order == $1.dataset.order ? $0.dataset.key < $1.dataset.key : $0.dataset.order < $1.dataset.order }
    }

    /// False for the last dataset that is on and must stay on.
    func canToggleDataset(_ key: String) -> Bool {
        !isEnabledDataset(key) || ExerciseCollections.canHide(key, hiddenDatasets: hiddenDatasets)
    }

    func setDataset(_ key: String, enabled: Bool) {
        guard enabled || canToggleDataset(key) else { return }
        if enabled { hiddenDatasets.remove(key) } else { hiddenDatasets.insert(key) }
        persistCollectionsSoon()
    }

    /// Person whose server-stored collections the picker applies and saves:
    /// the active person (the web `SettingsContext` saves for
    /// `activePersonId` too), falling back to the Health sync person only
    /// before bootstrap has persisted an active person. The defaults key is
    /// `AppState.activePersonKey` (`preworkout.activePersonId`).
    private var collectionsPersonId: String? {
        let active = UserDefaults.standard.string(forKey: "preworkout.activePersonId") ?? ""
        if !active.isEmpty { return active }
        return HealthSync.syncPersonId()
    }

    /// Applies the server-stored collections once per load (per person), unless
    /// a local toggle landed while the settings were being fetched.
    private func applyServerCollections() async {
        guard let person = collectionsPersonId, collectionsAppliedPerson != person else { return }
        let before = hiddenDatasets
        let current = generation
        guard let settings = try? await api.settings(person: person) else { return }
        guard current == generation, hiddenDatasets == before, collectionsPersonId == person else { return }
        let known = Set(datasets.map(\.dataset.key))
        hiddenDatasets = ExerciseCollections.hiddenDatasets(
            serverCollections: settings.exerciseCollections,
            knownKeys: known,
            currentHidden: before
        )
        lastPersistedHidden = hiddenDatasets
        collectionsAppliedPerson = person
    }

    /// Persists the selected collections through the settings API
    /// (changing only this field of the newest profile), serialized so rapid
    /// toggles cannot overtake each other. Offline saves queue in the outbox
    /// kind `.profile` via `saveSettings` and do not throw; a throw is a real
    /// refusal, so the local state reverts (unless a newer toggle landed).
    private func persistCollectionsSoon() {
        let previous = collectionsPersistTail
        // The person the toggle was made for, even if another one is active later.
        let person = collectionsPersonId
        collectionsPersistTail = Task { [weak self] in
            _ = await previous?.value
            guard !Task.isCancelled else { return }
            await self?.persistCollectionsNow(person: person)
        }
    }

    private func persistCollectionsNow(person: String?) async {
        // No signed-in person to save for: keep the local toggle state (it
        // lives in UserDefaults) but surface that it was not saved instead of
        // returning silently. The next successful persist clears the error.
        guard let person else {
            error = String(localized: "A change was not saved")
            return
        }
        let current = generation
        let stateAtStart = hiddenDatasets
        let collections = ExerciseCollections.serverCollections(hiddenDatasets: stateAtStart)
        do {
            try await api.updateSettings(person: person) { $0.exerciseCollections = collections }
            guard current == generation else { return }
            lastPersistedHidden = stateAtStart
            collectionsAppliedPerson = person
            error = nil
        } catch {
            guard current == generation else { return }
            if hiddenDatasets == stateAtStart { hiddenDatasets = lastPersistedHidden }
            self.error = error.localizedDescription
        }
    }

    func loadIfNeeded() async {
        if !loaded, let cached: [Exercise] = DiskCache.read("exercises") {
            set(cached)
            loaded = true
            error = nil
            Task { await load() }
            return
        }
        if !loaded && !isLoading { await load() }
        else if loaded { Task { await load() } }
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        let current = generation
        // After a reset the flag belongs to the next account's load.
        defer { if current == generation { isLoading = false } }
        do {
            let list = try await api.exercises()
            guard current == generation else { return }
            set(list)
            error = nil
            loaded = true
            await loadHidden()
            guard current == generation else { return }
            await applyServerCollections()
        } catch {
            guard current == generation else { return }
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    func name(_ id: String) -> String { byId[id]?.name ?? id }

    func upsert(_ exercise: Exercise) {
        var list = all.filter { $0.id != exercise.id }
        list.append(exercise)
        set(list)
    }

    func remove(_ id: String) { set(all.filter { $0.id != id }) }

    /// The server gave an exercise created offline another id (older servers).
    func remap(from: String, to: String) {
        if hiddenIds.remove(from) != nil { hiddenIds.insert(to) }
        remove(from)
        if loaded { Task { await load() } }
    }

    /// Forgets everything of the signed-out account, including requests still running.
    /// The dataset switches come back from the profile after the next sign-in.
    func reset() {
        generation += 1
        collectionsPersistTail?.cancel()
        collectionsPersistTail = nil
        isLoading = false
        all = []
        byId = [:]
        loaded = false
        error = nil
        hiddenIds = []
        hiddenDatasets = []
        collectionsAppliedPerson = nil
        lastPersistedHidden = hiddenDatasets
    }

    private func set(_ list: [Exercise]) {
        all = list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        byId = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }
}

struct DatasetCount: Identifiable {
    let dataset: ExerciseDataset
    let count: Int
    var id: String { dataset.key }
}

/// A source of exercises in the shared library (column `source` on the server).
/// The calisthenics seed merges two Hugging Face datasets, so they are one here.
struct ExerciseDataset: Identifiable, Hashable {
    let key: String
    var id: String { key }

    static func key(of exercise: Exercise) -> String {
        if exercise.isCustom { return "custom" }
        switch exercise.source ?? "" {
        case "martjn", "rafaeljaime", "merged": return "calisthenics"
        case "free-exercise-db": return "gym"
        case "": return "other"
        case let other: return other
        }
    }

    var order: Int {
        switch key {
        case "calisthenics": return 0
        case "gym": return 1
        case "custom": return 2
        default: return 3
        }
    }

    var icon: String {
        switch key {
        case "calisthenics": return "figure.gymnastics"
        case "gym": return "dumbbell"
        case "custom": return "person.crop.circle"
        default: return "square.stack.3d.up"
        }
    }

    var title: String {
        switch key {
        case "calisthenics": return String(localized: "Calisthenics")
        case "gym": return String(localized: "Gym")
        case "custom": return String(localized: "Your exercises")
        case "other": return String(localized: "common.other")
        default: return key
        }
    }

    var detail: String? {
        switch key {
        case "calisthenics": return String(localized: "Martjn and RafaelJaime datasets (Hugging Face)")
        case "gym": return String(localized: "free-exercise-db: gym, mobility, cardio")
        case "custom": return String(localized: "Exercises you added")
        default: return nil
        }
    }
}
