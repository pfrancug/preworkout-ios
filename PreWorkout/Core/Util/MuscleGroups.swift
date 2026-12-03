import Foundation

/// Muscle-group taxonomy, the same one the web app uses for its muscle map
/// (`shared/muscleGroups.ts`): raw exercise muscle labels map to groups with weights.
enum MuscleGroup: String, CaseIterable, Hashable {
    case chest = "chest"
    case deltoidsFront = "deltoids-front"
    case deltoidsSide = "deltoids-side"
    case deltoidsRear = "deltoids-rear"
    case biceps = "biceps"
    case triceps = "triceps"
    case forearm = "forearm"
    case abs = "abs"
    case obliques = "obliques"
    case trapezius = "trapezius"
    case upperBack = "upper-back"
    case lowerBack = "lower-back"
    case gluteal = "gluteal"
    case hipFlexors = "hip-flexors"
    case quadriceps = "quadriceps"
    case hamstring = "hamstring"
    case adductors = "adductors"
    case abductors = "abductors"
    case calves = "calves"
    case tibialis = "tibialis"
    case neck = "neck"
}

enum MuscleMap {
    /// Lowercased raw label -> "group:weight,group:weight".
    private static let labels: [String: String] = [
        "chest": "chest:1",
        "pecs": "chest:1",
        "upper chest": "chest:1",
        "inner chest": "chest:1",
        "anterior deltoids": "deltoids-front:1",
        "anterior shoulder": "deltoids-front:1",
        "lateral deltoids": "deltoids-side:1",
        "rear deltoids": "deltoids-rear:1",
        "shoulders": "deltoids-front:0.3333333,deltoids-side:0.3333333,deltoids-rear:0.3333333",
        "deltoids": "deltoids-front:0.3333333,deltoids-side:0.3333333,deltoids-rear:0.3333333",
        "rotator cuff": "deltoids-rear:0.5,upper-back:0.5",
        "biceps": "biceps:1",
        "brachialis": "biceps:1",
        "triceps": "triceps:1",
        "forearms": "forearm:1",
        "wrists": "forearm:1",
        "grip": "forearm:1",
        "wrist flexors": "forearm:1",
        "wrist extensors": "forearm:1",
        "abdominals": "abs:1",
        "rectus abdominis": "abs:1",
        "abs": "abs:1",
        "transverse abdominis": "abs:1",
        "core": "abs:0.5,obliques:0.5",
        "deep core stabilizers": "abs:0.5,obliques:0.5",
        "obliques": "obliques:1",
        "serratus anterior": "obliques:1",
        "intercostals": "obliques:1",
        "traps": "trapezius:1",
        "trapezius": "trapezius:1",
        "upper trapezius": "trapezius:1",
        "mid trapezius": "trapezius:1",
        "lower trapezius": "trapezius:1",
        "neck": "neck:0.5,trapezius:0.5",
        "lats": "upper-back:1",
        "upper lats": "upper-back:1",
        "mid lats": "upper-back:1",
        "middle back": "upper-back:1",
        "rhomboids": "upper-back:1",
        "teres major": "upper-back:1",
        "upper back": "upper-back:1",
        "scapular stabilizers": "upper-back:1",
        "thoracic spine": "upper-back:1",
        "back": "upper-back:0.5,lower-back:0.5",
        "lower back": "lower-back:1",
        "erector spinae": "lower-back:1",
        "spinal erectors": "lower-back:1",
        "multifidus": "lower-back:1",
        "quadratus lumborum": "lower-back:1",
        "lumbar spine": "lower-back:1",
        "glutes": "gluteal:1",
        "gluteus medius": "gluteal:1",
        "piriformis": "gluteal:1",
        "hip rotators": "gluteal:1",
        "hip external rotators": "gluteal:1",
        "hips": "gluteal:0.5,hip-flexors:0.5",
        "hip flexors": "hip-flexors:1",
        "psoas": "hip-flexors:1",
        "rectus femoris": "quadriceps:0.5,hip-flexors:0.5",
        "quadriceps": "quadriceps:1",
        "quads": "quadriceps:1",
        "hamstrings": "hamstring:1",
        "adductors": "adductors:1",
        "hip adductors": "adductors:1",
        "inner thighs": "adductors:1",
        "groin": "adductors:1",
        "abductors": "abductors:1",
        "calves": "calves:1",
        "gastrocnemius": "calves:1",
        "soleus": "calves:1",
        "achilles tendon": "calves:1",
        "ankles": "calves:1",
        "tibialis anterior": "tibialis:1",
    ]

    private static func groups(for label: String) -> [(MuscleGroup, Double)] {
        guard let spec = labels[label.trimmingCharacters(in: .whitespaces).lowercased()] else { return [] }
        return spec.split(separator: ",").compactMap { part in
            let pair = part.split(separator: ":")
            guard pair.count == 2, let group = MuscleGroup(rawValue: String(pair[0])), let weight = Double(pair[1]) else { return nil }
            return (group, weight)
        }
    }

    /// Group weights for one exercise: primary labels count 1, the rest 0.5
    /// (all 1 when no primary list). Labels without a mapping are skipped.
    static func weights(muscles: [String], primary: [String]) -> [MuscleGroup: Double] {
        let primaryKeys = Set(primary.map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
        let hasPrimary = !primaryKeys.isEmpty
        let all = Set((muscles + primary).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        var result: [MuscleGroup: Double] = [:]
        for label in all {
            let role = hasPrimary && !primaryKeys.contains(label.lowercased()) ? 0.5 : 1.0
            for (group, weight) in groups(for: label) {
                result[group] = max(result[group] ?? 0, role * weight)
            }
        }
        return result
    }
}
