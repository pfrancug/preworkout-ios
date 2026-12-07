import Foundation

/// Localized names of the API's enum values (`shared/training.ts`, `shared/ai.ts`).
enum Labels {
    static let modalities = ["calisthenics", "gym", "cardio", "mobility", "other"]
    static let categories = ["push", "pull", "legs", "core", "skill", "mobility", "explosive"]
    static let difficulties = ["beginner", "intermediate", "advanced", "elite"]
    static let measurements = ["reps", "hold", "reps_weight", "distance_time"]
    static let assistance = ["none", "band", "partner", "other"]

    static func modality(_ value: String) -> LocalizedStringResource {
        switch value {
        case "calisthenics": return "Calisthenics"
        case "gym": return "Gym"
        case "cardio": return "Cardio"
        case "mobility": return "Mobility"
        case "other": return "common.other"
        default: return LocalizedStringResource(stringLiteral: value)
        }
    }

    static func category(_ value: String) -> LocalizedStringResource {
        switch value {
        case "push": return "Push"
        case "pull": return "Pull"
        case "legs": return "Legs"
        case "core": return "Core"
        case "skill": return "Skills"
        case "mobility": return "Mobility"
        case "explosive": return "Explosive"
        default: return LocalizedStringResource(stringLiteral: value)
        }
    }

    static func difficulty(_ value: String) -> LocalizedStringResource {
        switch value {
        case "beginner": return "Beginner"
        case "intermediate": return "Intermediate"
        case "advanced": return "Advanced"
        case "elite": return "Elite"
        default: return LocalizedStringResource(stringLiteral: value)
        }
    }

    static func measurement(_ value: String) -> LocalizedStringResource {
        switch value {
        case "reps": return "Reps"
        case "hold": return "Hold time"
        case "reps_weight": return "Reps + weight"
        case "distance_time": return "Distance / time"
        default: return LocalizedStringResource(stringLiteral: value)
        }
    }

    static func assistance(_ value: String) -> LocalizedStringResource {
        switch value {
        case "none": return "No assistance"
        case "band": return "Band"
        case "partner": return "Partner"
        case "other": return "Other assistance"
        default: return LocalizedStringResource(stringLiteral: value)
        }
    }

    static func sex(_ value: String) -> LocalizedStringResource {
        switch value {
        case "male": return "Male"
        case "female": return "Female"
        default: return "Not set"
        }
    }

    /// Kind of an example link (`ExerciseLink.type`).
    static func linkType(_ value: String) -> LocalizedStringResource {
        switch value {
        case "page": return "Page"
        case "image": return "Image"
        case "gif": return "Animation"
        default: return LocalizedStringResource(stringLiteral: value)
        }
    }

    /// Dataset an exercise comes from (`Exercise.source`).
    static func source(_ value: String) -> LocalizedStringResource {
        switch value {
        case "free-exercise-db": return "Free Exercise DB"
        case "martjn": return "Martjn (calisthenics)"
        case "rafaeljaime": return "RafaelJaime (calisthenics)"
        case "merged": return "Calisthenics (merged)"
        case "custom": return "Custom"
        default: return LocalizedStringResource(stringLiteral: value)
        }
    }
}
