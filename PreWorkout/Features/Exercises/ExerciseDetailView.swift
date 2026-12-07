import SwiftUI

struct ExerciseDetailView: View {
    let exerciseId: String

    @Environment(ExerciseStore.self) private var store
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
                    Label("Nie udało się wczytać", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Spróbuj ponownie") { Task { await refresh() } }
                }
            } else {
                ProgressView()
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .appNavigationChrome()
        .alert("Błąd", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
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
                        if exercise.isCustom { Tag("Własne", color: .purple) }
                        if exercise.archived { Tag("Archiwum", color: .secondary) }
                        if store.isHidden(exercise.id) { Tag("Ukryte", color: .secondary) }
                    }
                }
                .padding(.vertical, 4)
                LabeledContent("Pomiar") { Text(Labels.measurement(exercise.measurement)) }
                if let family = exercise.family, !family.isEmpty {
                    LabeledContent("Rodzina", value: family)
                }
                if let source = exercise.source, !source.isEmpty {
                    LabeledContent("Źródło") { Text(Labels.source(source)) }
                }
                if let license = exercise.sourceLicense, !license.isEmpty {
                    LabeledContent("Licencja") { Text(verbatim: license) }
                }
            }

            if !exercise.muscles.isEmpty {
                Section("Mięśnie") {
                    if exercise.musclesPrimary.isEmpty {
                        Text(exercise.muscles.joined(separator: ", "))
                    } else {
                        LabeledContent("Główne") {
                            Text(exercise.musclesPrimary.joined(separator: ", ")).multilineTextAlignment(.trailing)
                        }
                        if !exercise.musclesSecondary.isEmpty {
                            LabeledContent("Pomocnicze") {
                                Text(exercise.musclesSecondary.joined(separator: ", ")).multilineTextAlignment(.trailing)
                            }
                        }
                    }
                }
            }

            if !exercise.equipment.isEmpty {
                Section("Sprzęt") { Text(exercise.equipment.joined(separator: ", ")) }
            }

            Section {
                if exercise.aliases.isEmpty {
                    Text("Brak aliasów").foregroundStyle(.secondary)
                } else {
                    ForEach(exercise.aliases, id: \.self) { Text($0) }
                }
                Button("Edytuj aliasy", systemImage: "pencil") { editingAliases = true }
            } header: {
                Text("Aliasy")
            } footer: {
                Text("Alternatywne nazwy, po których wyszukiwarka też znajdzie ćwiczenie.")
            }

            let chain = progression(of: exercise)
            if chain.count > 1 {
                Section("Progresja") {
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
                Section("Warianty") {
                    ForEach(exercise.variants, id: \.self) { Text($0) }
                }
            }

            if !exercise.description.isEmpty {
                Section("Opis") { MarkdownText(text: exercise.description) }
            }

            Section("Linki") {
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
                        Label("Szukaj przykładów (YouTube)", systemImage: "magnifyingglass")
                    }
                }
            }

            Section {
                Toggle(isOn: Binding(
                    get: { store.isHidden(exercise.id) },
                    set: { value in Task { await setHidden(exercise, value) } }
                )) {
                    Label("Ukryj ćwiczenie", systemImage: "eye.slash")
                }
            } footer: {
                Text("Ukryte ćwiczenie nie pojawia się w wyborze ćwiczenia podczas treningu na żywo. Na liście ćwiczeń zostaje widoczne z oznaczeniem.")
            }
        }
        .refreshable { await refresh() }
        .toolbar {
            if exercise.isCustom {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Edytuj", systemImage: "pencil") { editing = true }
                        Button("Usuń ćwiczenie z biblioteki", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .sheet(isPresented: $editing) { ExerciseEditorView(exercise: exercise) }
        .sheet(isPresented: $editingAliases) { AliasesEditorView(exercise: exercise) }
        .alert("Usunąć ćwiczenie z biblioteki?", isPresented: $confirmDelete) {
            Button("Usuń", role: .destructive) { Task { await delete(exercise) } }
            Button("Anuluj", role: .cancel) {}
        } message: {
            Text("Ćwiczenia użytego w planach lub treningach nie da się usunąć – możesz je zarchiwizować w edycji.")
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

    struct AliasItem: Identifiable, Hashable {
        let id = UUID()
        var text: String
    }

    init(exercise: Exercise) {
        self.exercise = exercise
        _aliases = State(initialValue: exercise.aliases.map { AliasItem(text: $0) })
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
                    Button("Dodaj alias", systemImage: "plus") { aliases.append(AliasItem(text: "")) }
                        .disabled(aliases.count >= 30)
                } footer: {
                    Text("Do 30 aliasów, każdy do 80 znaków.")
                }
                if let error {
                    Section { ErrorText(message: error) }
                }
            }
            .navigationTitle(exercise.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Anuluj") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Zapisz") { Task { await save() } }.bold()
                    }
                }
            }
            .sensoryFeedback(.success, trigger: saved)
        }
    }

    private func save() async {
        var unique: [String] = []
        for alias in aliases.map({ $0.text.trimmingCharacters(in: .whitespaces) }) where !alias.isEmpty {
            if !unique.contains(where: { $0.caseInsensitiveCompare(alias) == .orderedSame }) { unique.append(alias) }
        }
        if unique.contains(where: { $0.count > 80 }) {
            error = String(localized: "Alias może mieć najwyżej 80 znaków.")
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
