import SwiftUI

/// Calculator inputs (sex, age, height, weight, activity) for the Calories
/// tab. Presentation only; the parent owns `CalculatorCache` and passes the
/// field bindings plus the read-only profile/footer values in.
struct CalculatorInputSection: View {
    @Binding var male: Bool?
    @Binding var age: Int?
    @Binding var height: Double?
    @Binding var weight: Double?
    @Binding var activity: Double?
    let birthDate: String?
    let weightDate: String?
    let serverWeight: Double?
    /// Failure of saving these fields to the profile.
    let error: String?

    var body: some View {
        Section {
            Picker("Sex", selection: $male) {
                Text("Male").tag(Bool?.some(true))
                Text("Female").tag(Bool?.some(false))
            }
            .pickerStyle(.segmented)
            .listRowSeparator(.hidden)
            if let birthDate, let age = BirthDate.validAge(from: birthDate) {
                LabeledContent("Age") {
                    Text("\(age) years").foregroundStyle(.secondary)
                }
            } else {
                IntField("Age", value: $age, unit: String(localized: "yrs"), limit: Limits.ageYears)
            }
            DecimalField("Height", value: $height, unit: "cm", limit: Limits.heightCm)
            DecimalField("weight.bodyWeight", value: $weight, unit: "kg", limit: Limits.bodyWeightKg)
            Picker("Activity level", selection: $activity) {
                Text("Choose").tag(Double?.none)
                ForEach(Calculator.activities) { option in
                    VStack(alignment: .leading) {
                        Text(option.title)
                        Text(option.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(Double?.some(option.value))
                }
            }
            .pickerStyle(.navigationLink)
            if let error { ErrorText(message: error) }
        } header: {
            Text("Your details")
        } footer: {
            if let date = weightDate, weight != nil, weight == serverWeight {
                Text("Weight from the diary: \(DayString.label(date)).")
            }
        }
    }
}
