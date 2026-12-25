import Foundation
import SwiftUI

/// Pure derivations for the Calories screen: calculator result and missing
/// fields, calorie plans, goal input cleaning/validation, weight text
/// parsing/formatting and goal-history sorting. No view state — every input
/// arrives as a parameter (bodies moved verbatim from `CaloriesView`).
enum CaloriesLogic {
    struct Plan: Identifiable {
        let id: String
        let title: LocalizedStringKey
        let kcal: Int
        let deficit: Int
        let color: Color
        let icon: String
    }

    static func result(cache: CalculatorCache) -> Calculator.Result? {
        guard let male = cache.male, let age = cache.age, let height = cache.height, let weight = cache.weight,
              let activity = cache.activity, Limits.ageYears.contains(Double(age)),
              Limits.heightCm.contains(height), Limits.bodyWeightKg.contains(weight) else { return nil }
        return Calculator.calculate(male: male, age: age, heightCm: height, weightKg: weight, activity: activity)
    }

    /// Calculator inputs still empty, in form order.
    static func missingFields(cache: CalculatorCache) -> [String] {
        var missing: [String] = []
        if cache.male == nil { missing.append(String(localized: "sex")) }
        if !Limits.ageYears.contains(Double(cache.age ?? 0)) { missing.append(String(localized: "age")) }
        if !Limits.heightCm.contains(cache.height ?? 0) { missing.append(String(localized: "height")) }
        if !Limits.bodyWeightKg.contains(cache.weight ?? 0) { missing.append(String(localized: "weight")) }
        if cache.activity == nil { missing.append(String(localized: "activity level")) }
        return missing
    }

    /// Lowest daily intake recommended without medical supervision (kcal).
    static func minimumKcal(male: Bool?) -> Int { male == true ? 1500 : 1200 }

    static func isBelowMinimum(_ kcal: Double?, male: Bool?) -> Bool {
        guard let kcal, kcal > 0 else { return false }
        return kcal < Double(minimumKcal(male: male))
    }

    static func plans(for result: Calculator.Result) -> [Plan] {
        [
            Plan(id: "maintain", title: "Maintain weight", kcal: result.maintain, deficit: 0, color: .green, icon: "scalemass"),
            Plan(id: "mild", title: "Mild weight loss", kcal: result.mild, deficit: Calculator.mildDeficit, color: .yellow, icon: "chart.line.downtrend.xyaxis"),
            Plan(id: "loss", title: "Weight loss", kcal: result.loss, deficit: Calculator.moderateDeficit, color: .orange, icon: "arrow.down"),
            Plan(id: "extreme", title: "Extreme weight loss", kcal: result.extreme, deficit: Calculator.extremeDeficit, color: .red, icon: "bolt.fill"),
        ]
    }

    /// Active plan = the saved daily goal's calories.
    static func activeKcal(savedGoal: NutritionGoal?) -> Int? {
        savedGoal?.kcal.map { Calculator.jsRound($0) }
    }

    static func goalInput(_ goal: NutritionGoal?) -> NutritionGoalInput {
        NutritionGoalInput(kcal: goal?.kcal, protein: goal?.protein, fat: goal?.fat, carbs: goal?.carbs)
    }

    /// Profile number text; "," and "." are both decimal separators.
    static func parseNumber(_ raw: String) -> Double? {
        Double(raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }

    static func parseWeight(_ raw: String) -> Double? {
        parseNumber(raw).within(Limits.bodyWeightKg)
    }

    static func weightText(_ value: Double) -> String {
        value == value.rounded() ? String(value.safeInt) : String(format: "%.2f", value)
    }

    static func sortedHistory(_ history: [NutritionGoalVersion]) -> [NutritionGoalVersion] {
        history.sorted { $0.validFrom > $1.validFrom }
    }

    static func cleanedGoalValue(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return Double(Calculator.jsRound(value))
    }

    static func cleanedGoalInput(_ input: NutritionGoalInput) -> NutritionGoalInput {
        NutritionGoalInput(kcal: cleanedGoalValue(input.kcal), protein: cleanedGoalValue(input.protein),
                           fat: cleanedGoalValue(input.fat), carbs: cleanedGoalValue(input.carbs))
    }

    static func validationError(for body: NutritionGoalInput) -> String? {
        if let kcal = body.kcal, !Limits.dailyGoalKcal.contains(kcal) {
            return Limits.dailyGoalKcal.message
        }
        if [body.protein, body.fat, body.carbs].contains(where: { !Limits.goalMacroGrams.contains($0 ?? 0) }) {
            return Limits.goalMacroGrams.message
        }
        return nil
    }

    static func currentGoal(fromSaved saved: NutritionGoal?) -> NutritionGoal? {
        saved.flatMap { g -> NutritionGoal? in
            g.kcal == nil && g.protein == nil && g.fat == nil && g.carbs == nil ? nil : g
        }
    }
}

enum GoalFormat {
    /// "2 300 kcal · B 140 g · T 60 g · W 290 g"; only "2 300 kcal" unless all three macros are set.
    static func summary(_ kcal: Double?, _ protein: Double?, _ fat: Double?, _ carbs: Double?) -> String {
        func value(_ v: Double?) -> String { v.map { Calculator.jsRound($0).grouped } ?? "–" }
        guard let protein, let fat, let carbs, protein > 0, fat > 0, carbs > 0 else {
            return String(localized: "\(value(kcal)) kcal")
        }
        return String(localized: "\(value(kcal)) kcal · P \(value(protein)) g · F \(value(fat)) g · C \(value(carbs)) g")
    }
}
