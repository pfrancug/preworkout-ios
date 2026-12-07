import SwiftUI

/// Shared card chrome for the Today tab: caps title row (optional
/// chevron) over the content, glass background. Moved verbatim from
/// `TodayView.card(_:chevron:content:)`; the parent keeps owning data.
struct TodayCard<Content: View>: View {
    let title: LocalizedStringKey
    let chevron: Bool
    let content: Content

    init(_ title: LocalizedStringKey, chevron: Bool = true, @ViewBuilder content: () -> Content) {
        self.title = title
        self.chevron = chevron
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).lvCaps()
                Spacer()
                if chevron {
                    Image(systemName: "chevron.right")
                        .font(.system(.caption2, weight: .semibold))
                        .foregroundStyle(LV.faint)
                }
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lvGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// Muted subheadline placeholder text (moved from `TodayView.mutedText`).
struct TodayMutedText: View {
    let key: LocalizedStringKey

    init(_ key: LocalizedStringKey) {
        self.key = key
    }

    var body: some View {
        Text(key)
            .font(.system(.subheadline))
            .foregroundStyle(LV.muted)
    }
}
