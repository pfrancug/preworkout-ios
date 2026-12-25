import Foundation

extension APIClient {
    /// Activity categories of a person. The server answers `null` until categories are saved
    /// for the first time; the built-in ones apply then, as in the web app.
    func activityCategories(person id: String) async throws -> [ActivityCategory] {
        let saved: [ActivityCategory]? = try await get(
            personPath(id) + "/categories", cache: cacheKey("categories", person: id)
        )
        return saved ?? ActivityCategory.builtIn
    }
}

extension ActivityCategory {
    /// The categories of a new profile, exactly as the server stores them
    /// (`DEFAULT_CATEGORIES`); shown through `displayName`.
    static var builtIn: [ActivityCategory] {
        [
            ActivityCategory(id: "run", icon: "footprints", name: "Run", color: "green"),
            ActivityCategory(id: "workout", icon: "dumbbell", name: "Workout", color: "orange"),
            ActivityCategory(
                id: "personal-training", icon: "heart-pulse", name: "Personal Training", color: "sky"
            ),
        ]
    }

    /// Name to show: a default category is translated until the user renames it.
    /// The stored name never changes.
    var displayName: String {
        switch (id, name) {
        case ("run", "Run"): return String(localized: "Run")
        case ("workout", "Workout"): return String(localized: "Workout")
        case ("personal-training", "Personal Training"): return String(localized: "Personal training")
        default: return name
        }
    }
}
