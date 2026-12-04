import HealthKit

/// Names and symbols of HealthKit workout activity types (Health workouts in history).
enum HealthActivity {
    private struct Info {
        let slug: String
        let symbol: String
    }

    private static let table: [HKWorkoutActivityType: Info] = [
        .running: Info(slug: "running", symbol: "figure.run"),
        .walking: Info(slug: "walking", symbol: "figure.walk"),
        .cycling: Info(slug: "cycling", symbol: "figure.outdoor.cycle"),
        .swimming: Info(slug: "swimming", symbol: "figure.pool.swim"),
        .hiking: Info(slug: "hiking", symbol: "figure.hiking"),
        .yoga: Info(slug: "yoga", symbol: "figure.yoga"),
        .traditionalStrengthTraining: Info(slug: "strength training", symbol: "figure.strengthtraining.traditional"),
        .functionalStrengthTraining: Info(slug: "functional strength training", symbol: "figure.strengthtraining.functional"),
        .highIntensityIntervalTraining: Info(slug: "HIIT", symbol: "figure.highintensity.intervaltraining"),
        .rowing: Info(slug: "rowing", symbol: "figure.rower"),
        .elliptical: Info(slug: "elliptical", symbol: "figure.elliptical"),
        .stairClimbing: Info(slug: "stair climbing", symbol: "figure.stair.stepper"),
        .crossTraining: Info(slug: "cross training", symbol: "figure.cross.training"),
        .coreTraining: Info(slug: "core training", symbol: "figure.core.training"),
        .pilates: Info(slug: "pilates", symbol: "figure.pilates"),
        .mixedCardio: Info(slug: "mixed cardio", symbol: "figure.mixed.cardio"),
        .flexibility: Info(slug: "flexibility", symbol: "figure.flexibility"),
        .cooldown: Info(slug: "cooldown", symbol: "figure.cooldown"),
        .tennis: Info(slug: "tennis", symbol: "figure.tennis"),
        .soccer: Info(slug: "soccer", symbol: "figure.soccer"),
        .basketball: Info(slug: "basketball", symbol: "figure.basketball"),
        .climbing: Info(slug: "climbing", symbol: "figure.climbing"),
        .martialArts: Info(slug: "martial arts", symbol: "figure.martial.arts"),
        .boxing: Info(slug: "boxing", symbol: "figure.boxing"),
        .kickboxing: Info(slug: "kickboxing", symbol: "figure.kickboxing"),
        .skatingSports: Info(slug: "skating", symbol: "figure.skating"),
        .snowboarding: Info(slug: "snowboarding", symbol: "figure.snowboarding"),
        .downhillSkiing: Info(slug: "downhill skiing", symbol: "figure.skiing.downhill"),
        .crossCountrySkiing: Info(slug: "cross-country skiing", symbol: "figure.skiing.crosscountry"),
        .jumpRope: Info(slug: "jump rope", symbol: "figure.jumprope"),
        .golf: Info(slug: "golf", symbol: "figure.golf"),
        .badminton: Info(slug: "badminton", symbol: "figure.badminton"),
        .tableTennis: Info(slug: "table tennis", symbol: "figure.table.tennis"),
        .volleyball: Info(slug: "volleyball", symbol: "figure.volleyball"),
        .surfingSports: Info(slug: "surfing", symbol: "figure.surfing"),
        .paddleSports: Info(slug: "paddle sports", symbol: "oar.2.crossed"),
        .socialDance: Info(slug: "dance", symbol: "figure.socialdance"),
        .cardioDance: Info(slug: "cardio dance", symbol: "figure.dance"),
        .other: Info(slug: "other", symbol: "figure.mixed.cardio"),
    ]

    /// English name stored on the server (MCP output).
    static func slug(_ type: HKWorkoutActivityType) -> String {
        table[type]?.slug ?? "activity \(type.rawValue)"
    }

    static func symbol(_ raw: Int) -> String {
        guard let type = HKWorkoutActivityType(rawValue: UInt(max(0, raw))) else { return "heart" }
        return table[type]?.symbol ?? "heart"
    }

    /// Localized name shown in the app.
    static func title(_ raw: Int) -> String {
        guard let type = HKWorkoutActivityType(rawValue: UInt(max(0, raw))) else {
            return String(localized: "Aktywność")
        }
        switch type {
        case .running: return String(localized: "Bieganie")
        case .walking: return String(localized: "Spacer")
        case .cycling: return String(localized: "Rower")
        case .swimming: return String(localized: "Pływanie")
        case .hiking: return String(localized: "Wędrówka")
        case .yoga: return String(localized: "Joga")
        case .traditionalStrengthTraining: return String(localized: "Trening siłowy")
        case .functionalStrengthTraining: return String(localized: "Trening funkcjonalny")
        case .highIntensityIntervalTraining: return String(localized: "Trening interwałowy")
        case .rowing: return String(localized: "Wioślarstwo")
        case .elliptical: return String(localized: "Orbitrek")
        case .stairClimbing: return String(localized: "Schody")
        case .crossTraining: return String(localized: "Cross training")
        case .coreTraining: return String(localized: "Trening core")
        case .pilates: return String(localized: "Pilates")
        case .mixedCardio: return String(localized: "Cardio")
        case .flexibility: return String(localized: "Rozciąganie")
        case .cooldown: return String(localized: "Schłodzenie")
        case .tennis: return String(localized: "Tenis")
        case .soccer: return String(localized: "Piłka nożna")
        case .basketball: return String(localized: "Koszykówka")
        case .climbing: return String(localized: "Wspinaczka")
        case .martialArts: return String(localized: "Sztuki walki")
        case .boxing: return String(localized: "Boks")
        case .kickboxing: return String(localized: "Kickboxing")
        case .skatingSports: return String(localized: "Łyżwy / rolki")
        case .snowboarding: return String(localized: "Snowboard")
        case .downhillSkiing: return String(localized: "Narciarstwo zjazdowe")
        case .crossCountrySkiing: return String(localized: "Narciarstwo biegowe")
        case .jumpRope: return String(localized: "Skakanka")
        case .golf: return String(localized: "Golf")
        case .badminton: return String(localized: "Badminton")
        case .tableTennis: return String(localized: "Tenis stołowy")
        case .volleyball: return String(localized: "Siatkówka")
        case .surfingSports: return String(localized: "Surfing")
        case .paddleSports: return String(localized: "Kajak / SUP")
        case .socialDance, .cardioDance: return String(localized: "Taniec")
        default: return String(localized: "Aktywność")
        }
    }
}
