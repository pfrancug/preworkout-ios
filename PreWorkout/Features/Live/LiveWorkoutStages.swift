import SwiftUI

/// Exercise title block above the hero: position, superset/combo badges,
/// name and variant.
struct LiveExerciseTitle: View {
    let name: String
    let index: Int
    let total: Int
    let groupLabel: String?
    let isCombo: Bool
    let variant: String?

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text("Ćwiczenie \(index + 1) z \(total)").lvCaps()
                if let groupLabel {
                    LVBadge(text: Text("Superseria \(groupLabel)"), colors: [LV.violet, LV.flame])
                }
                if isCombo {
                    LVBadge(text: Text("Combo"), colors: [LV.ice, LV.violet])
                }
            }
            Text(verbatim: name)
                .font(.system(isCombo ? .title2 : .title, weight: .semibold))
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .minimumScaleFactor(0.7)
            if let variant, !variant.isEmpty {
                Text(verbatim: variant).font(.system(.subheadline)).foregroundStyle(LV.muted)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// DONE: logged sets of this exercise as lime-checked chips (tap = fix).
struct LiveDoneStrip: View {
    let exercise: LiveExercise
    let planned: Int
    let mood: LiveMood
    let onEdit: (Int) -> Void

    var body: some View {
        VStack(spacing: 10) {
            LVDots(done: exercise.item.sets.count, total: planned, mood: mood)
            if exercise.item.sets.isEmpty {
                Text("Jeszcze nic nie zrobione").font(.system(.footnote)).foregroundStyle(LV.faint)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Zrobione").lvCaps(LV.lime.opacity(0.85))
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(Array(exercise.item.sets.enumerated()), id: \.offset) { setIndex, set in
                                    DoneChip(number: setIndex + 1, text: LiveFormat.set(set), warmup: set.isWarmup) {
                                        onEdit(setIndex)
                                    }
                                    .id(setIndex)
                                }
                            }
                        }
                        .onAppear { proxy.scrollTo(exercise.item.sets.count - 1, anchor: .trailing) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.bottom, 6)
    }
}

/// Empty workout (no plan): one short prompt to add the first exercise.
struct LiveEmptyStage: View {
    var body: some View {
        VStack(spacing: 10) {
            Spacer()
            Text("Trening bez planu").lvCaps()
            Text("Dodaj pierwsze ćwiczenie")
                .font(.system(.title, weight: .semibold))
                .multilineTextAlignment(.center)
            Text("Dodawaj ćwiczenia na bieżąco: wyszukiwarka wybacza literówki.")
                .font(.system(.subheadline))
                .foregroundStyle(LV.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 290)
            Spacer()
        }
    }
}

/// Full-screen pause state: elapsed time, resume, finish or discard.
struct LivePausedOverlay: View {
    let elapsedText: String
    let onResume: () -> Void
    let onFinish: () -> Void
    let onDiscard: () -> Void
    @ScaledMetric(relativeTo: .largeTitle) private var pausedTimerSize: CGFloat = 72
    @ScaledMetric(relativeTo: .largeTitle) private var orbIconSize: CGFloat = 38

    var body: some View {
        VStack(spacing: 22) {
            Text("Pauza").lvCaps()
            Text(verbatim: elapsedText)
                .font(.system(size: pausedTimerSize, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.horizontal, 24)
            Text("Pauza: zegar treningu i przerwa są zatrzymane.")
                .font(.system(.subheadline)).foregroundStyle(LV.muted)
                .multilineTextAlignment(.center).frame(maxWidth: 260)
            LVOrb(mood: .active, label: "Wznów") {
                onResume()
            } content: {
                Image(systemName: "play.fill").font(.system(size: orbIconSize)).offset(x: 3)
            }
            VStack(spacing: 10) {
                PausedActionButton(title: "Zakończ trening", icon: "flag.checkered", color: LV.text) {
                    onFinish()
                }
                PausedActionButton(title: "Porzuć trening", icon: "trash", color: LV.danger) {
                    onDiscard()
                }
            }
            .frame(maxWidth: 280)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Material.ultraThinMaterial.opacity(0.9))
        .background(Color.black.opacity(0.55))
        .transition(.opacity)
    }
}

private struct PausedActionButton: View {
    let title: LocalizedStringKey
    let icon: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(.callout, weight: .semibold))
                .foregroundStyle(color)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .lvGlass(Capsule())
        }
        .buttonStyle(LVPress(scale: 0.97))
    }
}
