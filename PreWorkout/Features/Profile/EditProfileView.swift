import PhotosUI
import SwiftUI

/// Edit the active person's profile: photo, name and the body parameters of the calculator.
struct EditProfileView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    var onSaved: (UserSettings) -> Void

    /// Last saved version (photo changes are saved at once).
    @State private var base: UserSettings
    @State private var form: UserSettings
    @State private var saving = false
    @State private var error: String?
    @State private var saved = 0
    @State private var photo: PhotosPickerItem?
    @State private var updatingPhoto = false
    @State private var confirmDiscard = false
    @FocusState private var heightFocused: Bool

    init(settings: UserSettings, onSaved: @escaping (UserSettings) -> Void) {
        self.onSaved = onSaved
        _base = State(initialValue: settings)
        _form = State(initialValue: settings)
    }

    var body: some View {
        Form {
            photoSection

            Section {
                LabeledContent("profile.firstName") {
                    TextField("–", text: $form.name)
                        .textContentType(.givenName)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Last name") {
                    TextField("–", text: $form.lastName)
                        .textContentType(.familyName)
                        .multilineTextAlignment(.trailing)
                }
            }

            Section {
                Picker("Sex", selection: $form.sex) {
                    ForEach(["", "male", "female"], id: \.self) { Text(Labels.sex($0)).tag($0) }
                }
                LabeledContent("Date of birth") {
                    if form.birthDate != nil {
                        DatePicker("Date of birth", selection: birthDateBinding,
                                   in: BirthDate.pickerRange(), displayedComponents: .date)
                            .labelsHidden()
                    } else {
                        Button("Pick a date") {
                            form.birthDate = BirthDate.iso(from: BirthDate.defaultDate())
                        }
                    }
                }
                if let age = form.effectiveAge {
                    LabeledContent("Age") {
                        Text("\(age) years").foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Height") {
                    HStack(spacing: 4) {
                        TextField("–", text: $form.height)
                            .keyboardType(.numberPad)
                            .focused($heightFocused)
                            .toolbar {
                                ToolbarItemGroup(placement: .keyboard) {
                                    if heightFocused {
                                        Spacer()
                                        Button("common.doneButton") { heightFocused = false }
                                    }
                                }
                            }
                            .multilineTextAlignment(.trailing)
                            .onChange(of: form.height) { _, value in
                                let digits = String(value.filter { $0.isASCII && $0.isNumber }.prefix(3))
                                if digits != value { form.height = digits }
                            }
                        Text(verbatim: "cm").foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Sex, age (from your date of birth) and height are used by the calorie calculator.")
            }

            if let error {
                Section { ErrorText(message: error) }
            }
        }
        .navigationTitle("Edit profile")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        // Hiding the back button also turns off the swipe-back gesture.
        .navigationBarBackButtonHidden(hasChanges)
        .interactiveDismissDisabled(hasChanges)
        .discardChangesAlert(isPresented: $confirmDiscard) { dismiss() }
        .toolbar {
            if hasChanges {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { confirmDiscard = true }
                        .disabled(saving)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save() } }
                    .disabled(!hasChanges || saving)
            }
        }
        .sensoryFeedback(.success, trigger: saved)
        .sensoryFeedback(.error, trigger: error) { _, new in new != nil }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task { await setPhoto(item) }
        }
        .onAppear {
            if isIncompleteProfile {
                Analytics.send("Onboarding.stepViewed", ["step": "profileSetup"])
            }
        }
    }

    private var photoSection: some View {
        let hasPhoto = !(base.avatarUrl ?? "").isEmpty
        return Section {
            VStack(spacing: 12) {
                ZStack {
                    AvatarView(url: base.avatarUrl, name: base.displayName)
                    if updatingPhoto {
                        ProgressView()
                            .frame(width: 72, height: 72)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                    }
                }
                HStack(spacing: 16) {
                    PhotosPicker(selection: $photo, matching: .images) {
                        (hasPhoto ? Text("Change photo") : Text("Add photo"))
                            .font(.subheadline)
                    }
                    if hasPhoto {
                        Button("Delete", role: .destructive) { Task { await removePhoto() } }
                            .font(.subheadline)
                    }
                }
                .buttonStyle(.borderless)
                .disabled(updatingPhoto)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
        .listRowBackground(Color.clear)
    }

    private var hasChanges: Bool {
        form.name != base.name || form.lastName != base.lastName
            || form.birthDate != base.birthDate || form.height != base.height || form.sex != base.sex
    }

    /// Nothing filled in yet; the age counts via the birth date or a sane legacy age.
    private var isIncompleteProfile: Bool {
        base.effectiveAge == nil
            && [base.name, base.lastName, base.height, base.sex]
                .allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    private var birthDateBinding: Binding<Date> {
        Binding(
            get: { form.birthDate.flatMap(BirthDate.date(from:)) ?? BirthDate.defaultDate() },
            set: { form.birthDate = BirthDate.iso(from: $0) }
        )
    }

    /// Only fields the user changed are checked: an old stored value must not block a save.
    private func validationError() -> String? {
        if form.birthDate != base.birthDate, let birthDate = form.birthDate,
           BirthDate.validAge(from: birthDate) == nil {
            return String(localized: "Age must be between 10 and 100 years.")
        }
        let height = form.height.trimmingCharacters(in: .whitespaces)
        if form.height != base.height, !height.isEmpty {
            guard let value = Int(height) else { return String(localized: "Height must be a number.") }
            if !Limits.heightCm.contains(Double(value)) { return Limits.heightCm.message }
        }
        return nil
    }

    /// The stored profile as it is now. The calculator, the weight screen or the web
    /// may have changed it since this screen opened.
    private func latestSettings(person: String) async -> UserSettings {
        (try? await APIClient.shared.settings(person: person)) ?? base
    }

    private func save() async {
        if let message = validationError() {
            error = message
            return
        }
        saving = true
        error = nil
        defer { saving = false }
        do {
            let person = appState.activePersonId
            let wasIncomplete = isIncompleteProfile
            let body = ProfileEdit.merged(base: base, form: form, onto: await latestSettings(person: person))
            try await APIClient.shared.saveSettings(body, person: person)
            Analytics.send(wasIncomplete ? "Profile.completed" : "Profile.edited")
            base = body
            form = body
            saved += 1
            onSaved(body)
            try? await appState.loadPeople()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func setPhoto(_ item: PhotosPickerItem) async {
        updatingPhoto = true
        defer {
            updatingPhoto = false
            photo = nil
        }
        guard let data = try? await item.loadTransferable(type: Data.self),
              let url = AvatarView.dataURL(from: data) else {
            error = String(localized: "Couldn't load the photo.")
            return
        }
        await persistPhoto(url)
    }

    private func removePhoto() async {
        updatingPhoto = true
        defer { updatingPhoto = false }
        await persistPhoto("")
    }

    /// Saves the photo alone; unsaved form edits stay in the form.
    private func persistPhoto(_ url: String) async {
        do {
            let person = appState.activePersonId
            var body = await latestSettings(person: person)
            body.avatarUrl = url
            try await APIClient.shared.saveSettings(body, person: person)
            base.avatarUrl = url
            form.avatarUrl = url
            saved += 1
            onSaved(body)
            try? await appState.loadPeople()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Applies the profile editor's changes to a freshly loaded profile.
enum ProfileEdit {
    /// `latest` with only the fields that differ between `base` (what the editor
    /// opened with) and `form` (what the user has now).
    static func merged(base: UserSettings, form: UserSettings, onto latest: UserSettings) -> UserSettings {
        var body = latest
        if form.name != base.name {
            body.name = form.name.trimmingCharacters(in: .whitespaces).capped(Limits.titleLength)
        }
        if form.lastName != base.lastName {
            body.lastName = form.lastName.trimmingCharacters(in: .whitespaces).capped(Limits.titleLength)
        }
        if form.sex != base.sex { body.sex = form.sex }
        if form.height != base.height { body.height = form.height.trimmingCharacters(in: .whitespaces) }
        if form.birthDate != base.birthDate {
            body.birthDate = form.birthDate
            // The server computes the age from the birth date; older builds read `age`.
            body.age = form.birthDate.flatMap { BirthDate.validAge(from: $0) }.map { String($0) } ?? ""
        }
        return body
    }
}
