import SwiftUI

struct ExerciseDetailView: View {
    let exerciseId: String

    @Environment(ExerciseStore.self) private var store
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var loadError: String?
    @State private var editing = false
    @State private var editingAliases = false
    @State private var confirmDelete = false
    @State private var actionError: String?
    @State private var deleted = 0

    var body: some View {
        Group {
            if let exercise = store.byId[exerciseId] {
                content(exercise)
            } else if let loadError {
                ContentUnavailableView {
                    Label("Couldn't load", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Try again") { Task { await refresh() } }
                }
            } else {
                ProgressView()
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .appNavigationChrome()
        .alert("Error", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
        .sensoryFeedback(.success, trigger: deleted)
        .task { await refresh() }
    }

    private func content(_ exercise: Exercise) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(exercise.name).font(.title2.bold())
                    HStack(spacing: 6) {
                        Tag(resource: Labels.modality(exercise.modality))
                        Tag(resource: Labels.category(exercise.category), color: .blue)
                        if let difficulty = exercise.difficulty {
                            Tag(resource: Labels.difficulty(difficulty), color: .orange)
                        }
                        if exercise.isCustom { Tag("Custom", color: .purple) }
                        if exercise.archived { Tag("exercise.archivedTag", color: .secondary) }
                        if store.isHidden(exercise.id) { Tag("Hidden", color: .secondary) }
                    }
                }
                .padding(.vertical, 4)
                LabeledContent("Measurement") { Text(Labels.measurement(exercise.measurement)) }
                if let family = exercise.family, !family.isEmpty {
                    LabeledContent("Family", value: family)
                }
                if let source = exercise.source, !source.isEmpty {
                    LabeledContent("Source") { Text(Labels.source(source)) }
                }
                if let license = exercise.sourceLicense, !license.isEmpty {
                    LabeledContent("License") { Text(verbatim: license) }
                }
            }

            if !exercise.muscles.isEmpty {
                Section("Muscles") {
                    if exercise.musclesPrimary.isEmpty {
                        Text(exercise.muscles.joined(separator: ", "))
                    } else {
                        LabeledContent("Primary") {
                            Text(exercise.musclesPrimary.joined(separator: ", ")).multilineTextAlignment(.trailing)
                        }
                        if !exercise.musclesSecondary.isEmpty {
                            LabeledContent("Secondary") {
                                Text(exercise.musclesSecondary.joined(separator: ", ")).multilineTextAlignment(.trailing)
                            }
                        }
                    }
                }
            }

            if !exercise.equipment.isEmpty {
                Section("Equipment") { Text(exercise.equipment.joined(separator: ", ")) }
            }

            Section {
                if exercise.aliases.isEmpty {
                    Text("No aliases").foregroundStyle(.secondary)
                } else {
                    ForEach(exercise.aliases, id: \.self) { Text($0) }
                }
                // Only an administrator may change a library exercise (the
                // server answers 404 to everyone else).
                if exercise.isCustom || appState.account?.isAdmin == true {
                    Button("Edit aliases", systemImage: "pencil") { editingAliases = true }
                }
            } header: {
                Text("Aliases")
            } footer: {
                Text("Alternative names the search will also match.")
            }

            let chain = progression(of: exercise)
            if chain.count > 1 {
                Section("Progression") {
                    ForEach(chain) { step in
                        if step.id == exercise.id {
                            Label(step.name, systemImage: "largecircle.fill.circle")
                                .fontWeight(.semibold)
                        } else {
                            NavigationLink {
                                ExerciseDetailView(exerciseId: step.id)
                            } label: {
                                Label(step.name, systemImage: isEasier(step, than: exercise, in: chain)
                                      ? "arrow.down.circle" : "arrow.up.circle")
                            }
                        }
                    }
                }
            }

            if !exercise.variants.isEmpty {
                Section("Variants") {
                    ForEach(exercise.variants, id: \.self) { Text($0) }
                }
            }

            if !exercise.description.isEmpty {
                Section("Description") { MarkdownText(text: exercise.description) }
            }

            Section("Links") {
                ForEach(exercise.links, id: \.url) { link in
                    if let url = URL(string: link.url) {
                        Link(destination: url) {
                            Label {
                                Text(verbatim: linkTitle(link))
                            } icon: {
                                Image(systemName: "arrow.up.forward.square")
                            }
                        }
                    }
                }
                if exercise.links.isEmpty, let url = exampleSearchURL(exercise) {
                    Link(destination: url) {
                        Label("Search examples (YouTube)", systemImage: "magnifyingglass")
                    }
                }
            }

            Section {
                Toggle(isOn: Binding(
                    get: { store.isHidden(exercise.id) },
                    set: { value in Task { await setHidden(exercise, value) } }
                )) {
                    Label("Hide exercise", systemImage: "eye.slash")
                }
            } footer: {
                Text("A hidden exercise does not appear in the exercise picker during a live workout. It stays in the exercise list, marked as hidden.")
            }
        }
        .refreshable { await refresh() }
        .toolbar {
            if exercise.isCustom {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Edit", systemImage: "pencil") { editing = true }
                        Button("Delete exercise from library", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel(Text("More"))
                }
            }
        }
        .sheet(isPresented: $editing) { ExerciseEditorView(exercise: exercise) }
        .sheet(isPresented: $editingAliases) { AliasesEditorView(exercise: exercise) }
        .alert("Delete this exercise from the library?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { Task { await delete(exercise) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("An exercise used in plans or workouts can't be deleted – archive it in Edit instead.")
        }
    }

    /// "`source`: type" label like the web exercise card, plus the link's license when present.
    private func linkTitle(_ link: ExerciseLink) -> String {
        var title = "\(link.source): \(String(localized: Labels.linkType(link.type)))"
        if let license = link.license, !license.isEmpty {
            title += " (\(license))"
        }
        return title
    }

    /// YouTube search for the canonical name (when the library has no example links),
    /// mirroring the web `exampleSearchUrl`.
    private func exampleSearchURL(_ exercise: Exercise) -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#")
        guard let query = "\(exercise.name) exercise".addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "https://www.youtube.com/results?search_query=\(query)")
    }

    /// Easier exercises (prev links) first, then this one, then harder (next links).
    private func progression(of exercise: Exercise) -> [Exercise] {
        var easier: [Exercise] = []
        var seen: Set<String> = [exercise.id]
        var cursor = exercise.prevExerciseId
        while let id = cursor, !seen.contains(id), let step = store.byId[id], easier.count < 20 {
            easier.insert(step, at: 0)
            seen.insert(id)
            cursor = step.prevExerciseId
        }
        var harder: [Exercise] = []
        cursor = exercise.nextExerciseId
        while let id = cursor, !seen.contains(id), let step = store.byId[id], harder.count < 20 {
            harder.append(step)
            seen.insert(id)
            cursor = step.nextExerciseId
        }
        return easier + [exercise] + harder
    }

    private func isEasier(_ step: Exercise, than exercise: Exercise, in chain: [Exercise]) -> Bool {
        guard let a = chain.firstIndex(where: { $0.id == step.id }),
              let b = chain.firstIndex(where: { $0.id == exercise.id }) else { return false }
        return a < b
    }

    private func refresh() async {
        await store.loadIfNeeded()
        do {
            store.upsert(try await APIClient.shared.exercise(exerciseId))
            loadError = nil
        } catch {
            if !Task.isCancelled && store.byId[exerciseId] == nil { loadError = error.localizedDescription }
        }
    }

    private func setHidden(_ exercise: Exercise, _ hidden: Bool) async {
        do {
            try await store.setHidden(exercise.id, hidden: hidden)
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func delete(_ exercise: Exercise) async {
        do {
            try await APIClient.shared.deleteExercise(exercise.id)
            deleted += 1
            dismiss()
            store.remove(exercise.id)
        } catch {
            actionError = error.localizedDescription
        }
    }
}

/// Sheet: alternative names of an exercise (library or custom).
struct AliasesEditorView: View {
    let exercise: Exercise

    @Environment(ExerciseStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var aliases: [AliasItem]
    @State private var saving = false
    @State private var error: String?
    @State private var saved = 0
    @State private var original: [String]
    @State private var confirmDiscard = false

    struct AliasItem: Identifiable, Hashable {
        let id = UUID()
        var text: String
    }

    init(exercise: Exercise) {
        self.exercise = exercise
        _aliases = State(initialValue: exercise.aliases.map { AliasItem(text: $0) })
        _original = State(initialValue: exercise.aliases)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach($aliases) { $alias in
                        TextField("Alias", text: $alias.text)
                            .autocorrectionDisabled()
                    }
                    .onDelete { aliases.remove(atOffsets: $0) }
                    Button("Add alias", systemImage: "plus") { aliases.append(AliasItem(text: "")) }
                        .disabled(aliases.count >= 30)
                } footer: {
                    Text("Up to 30 aliases, 80 characters each.")
                }
                if let error {
                    Section { ErrorText(message: error) }
                }
            }
            .navigationTitle(exercise.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if isDirty { confirmDiscard = true } else { dismiss() }
                    }
                    .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Save") { Task { await save() } }.bold()
                    }
                }
            }
            .discardChangesAlert(isPresented: $confirmDiscard) { dismiss() }
            .interactiveDismissDisabled(isDirty || saving)
            .sensoryFeedback(.success, trigger: saved)
        }
    }

    private var isDirty: Bool {
        aliases.map(\.text).filter { !$0.isEmpty } != original
    }

    private func save() async {
        var unique: [String] = []
        for alias in aliases.map({ $0.text.trimmingCharacters(in: .whitespaces) }) where !alias.isEmpty {
            if !unique.contains(where: { $0.caseInsensitiveCompare(alias) == .orderedSame }) { unique.append(alias) }
        }
        if unique.contains(where: { $0.count > 80 }) {
            error = String(localized: "An alias can be at most 80 characters.")
            return
        }
        saving = true
        error = nil
        defer { saving = false }
        do {
            store.upsert(try await APIClient.shared.saveAliases(unique, exercise: exercise.id))
            saved += 1
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
