import SwiftUI

/// Lime check + "1 · 8 × 10 kg": a set that is done.
struct DoneChip: View {
    let number: Int
    let text: String
    let warmup: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "checkmark")
                    .font(.system(.caption2, weight: .heavy))
                    .foregroundStyle(.black)
                    .frame(width: 20, height: 20)
                    .background(warmup ? LV.gold : LV.lime, in: Circle())
                Text(verbatim: "\(number)").font(.system(.footnote, weight: .heavy)).foregroundStyle(LV.lime)
                Text(verbatim: text).font(.system(.subheadline, weight: .medium)).foregroundStyle(LV.muted).monospacedDigit()
            }
            .padding(.leading, 6)
            .padding(.trailing, 12)
            .frame(height: 44)
            .background(LV.lime.opacity(0.08), in: Capsule())
            .overlay(Capsule().stroke(LV.lime.opacity(0.25), lineWidth: 1))
        }
        .buttonStyle(LVPress(scale: 0.94))
        .accessibilityLabel(Text("Done set \(number)"))
    }
}

struct SideButton: View {
    let icon: String
    let label: Text
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(.body, weight: .semibold))
                    .frame(width: 56, height: 56)
                    .lvGlass(Circle())
                label.font(.system(.caption, weight: .medium)).foregroundStyle(LV.muted)
            }
        }
        .buttonStyle(LVPress())
        .foregroundStyle(LV.text)
    }
}

struct NextCard: View {
    let caption: Text
    let name: String
    let detail: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { card }
            .buttonStyle(LVPress(scale: 0.97))
            .foregroundStyle(LV.text)
            .padding(.bottom, 8)
    }

    private var card: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                caption.lvCaps()
                Text(verbatim: name).font(.system(.body, weight: .bold)).lineLimit(1)
                if !detail.isEmpty {
                    Text(verbatim: detail).font(.system(.subheadline)).foregroundStyle(LV.muted).lineLimit(1).monospacedDigit()
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").foregroundStyle(LV.faint)
        }
        .padding(16)
        .lvGlass(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

/// One centred orb column (empty / rest / complete stages).
struct OrbColumn: View {
    let mood: LiveMood
    let label: Text
    let a11y: LocalizedStringKey
    let icon: String
    let action: () -> Void
    @ScaledMetric(relativeTo: .largeTitle) private var orbIconSize: CGFloat = 38

    var body: some View {
        VStack(spacing: 8) {
            LVOrb(mood: mood, label: a11y, action: action) {
                Image(systemName: icon).font(.system(size: orbIconSize, weight: .bold))
            }
            label.font(.system(.subheadline, weight: .bold))
        }
        .padding(.bottom, 34)
    }
}

/// Visible previous/next exercise buttons just above the dock, in the
/// thumb zone: the swipe stays, but browsing no longer depends on
/// discovering it. Same LV pills and 44 pt hit height as the rest stage.
struct LiveExerciseNav: View {
    let current: Int
    let total: Int
    let onPrevious: () -> Void
    let onNext: () -> Void

    var body: some View {
        let isFirst = current <= 0
        let isLast = current >= total - 1
        return HStack(spacing: 12) {
            LVPill(action: onPrevious) {
                Image(systemName: "chevron.left")
                Text("Previous").lineLimit(1).minimumScaleFactor(0.8)
            }
            .layoutPriority(1)
            .opacity(isFirst ? 0.35 : 1)
            .disabled(isFirst)
            Spacer(minLength: 8)
            // The buttons get their full labels first; the counter shortens.
            ViewThatFits(in: .horizontal) {
                Text("Exercise \(current + 1) of \(total)").lvCaps()
                Text(verbatim: "\(current + 1) / \(total)").lvCaps()
            }
            .lineLimit(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Exercise \(current + 1) of \(total)"))
            Spacer(minLength: 8)
            LVPill(action: onNext) {
                Text("Next").lineLimit(1).minimumScaleFactor(0.8)
                Image(systemName: "chevron.right")
            }
            .accessibilityLabel(Text("Next exercise"))
            .layoutPriority(1)
            .opacity(isLast ? 0.35 : 1)
            .disabled(isLast)
        }
    }
}
