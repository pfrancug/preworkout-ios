import Foundation

/// Text shown to the user for a failure: never decoder internals, never the server's English
/// validation text.
enum UserMessage {
    static func text(for error: Error) -> String {
        if error is DecodingError { return unreadableData }
        switch error {
        case APIError.decoding:
            return unreadableData
        case APIError.http(400, let message) where !APIError.looksLikeDriverMessage(message):
            return validation(message) ?? String(localized: "The server didn't accept these values. Check them and try again.")
        default:
            return error.localizedDescription
        }
    }

    static var unreadableData: String {
        String(localized: "The app couldn't read the server's answer. Try again, or update the app if this keeps happening.")
    }

    /// Translation of a known validation answer (`shared/age.ts`, `shared/data.ts` in the web repo).
    static func validation(_ message: String) -> String? {
        if message == OutboxRules.rejectedNumberMessage { return message }
        if message.hasPrefix("Age must be between") || message.localizedCaseInsensitiveContains("birthDate") {
            return String(localized: "Age must be between 10 and 100 years.")
        }
        if message.hasPrefix("This activity belongs to a workout") {
            return String(localized: "This activity belongs to a workout, so its day can't be changed.")
        }
        if message.hasPrefix("Height must be between") { return Limits.heightCm.message }
        if message.hasPrefix("Weight must be between") { return Limits.bodyWeightKg.message }
        return nil
    }
}
