import SwiftUI

/// Period navigation header (previous/next) above the calendar grid.
struct CalendarPeriodHeader: View {
    let title: String
    var onShift: (Int) -> Void

    var body: some View {
        HStack {
            Button {
                onShift(-1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(Text("Previous period"))
            Spacer()
            Text(verbatim: title)
                .font(.headline)
            Spacer()
            Button {
                onShift(1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(Text("Next period"))
        }
        .buttonStyle(.borderless)
    }
}

/// Weekday caption row above the month grid.
struct CalendarWeekdayRow: View {
    let symbols: [String]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(symbols.enumerated()), id: \.offset) { _, symbol in
                Text(verbatim: symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

/// The month grid: one `CalendarDayCell` per day, blanks for padding.
struct CalendarMonthGrid: View {
    let cells: [Date?]
    let selected: String
    let today: String
    let items: [String: [CalendarItem]]
    let notes: [String: String]
    var onSelect: (String) -> Void

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)
        return LazyVGrid(columns: columns, spacing: 6) {
            ForEach(Array(cells.enumerated()), id: \.offset) { _, date in
                if let date {
                    let key = DayString.string(from: date)
                    CalendarDayCell(
                        date: date,
                        isSelected: key == selected,
                        isToday: key == today,
                        dayItems: items[key] ?? [],
                        hasNote: !(notes[key] ?? "").isEmpty,
                        onSelect: { onSelect(key) }
                    )
                } else {
                    Color.clear.frame(height: 44)
                }
            }
        }
    }
}

/// One selectable day in the month grid, with up to three activity
/// dots and a note marker.
struct CalendarDayCell: View {
    let date: Date
    let isSelected: Bool
    let isToday: Bool
    let dayItems: [CalendarItem]
    let hasNote: Bool
    var onSelect: () -> Void
    @ScaledMetric(relativeTo: .callout) private var numberSize: CGFloat = 30

    var body: some View {
        Button {
            onSelect()
        } label: {
            VStack(spacing: 3) {
                Text(verbatim: String(Calendar.current.component(.day, from: date)))
                    .font(.callout.weight(isToday ? .bold : .regular))
                    .foregroundStyle(isSelected ? Color.white : (isToday ? Color.accentColor : Color.primary))
                    .frame(width: min(numberSize, 44), height: min(numberSize, 44))
                    .background {
                        if isSelected {
                            Circle().fill(Color.accentColor)
                        } else if isToday {
                            Circle().strokeBorder(Color.accentColor, lineWidth: 1.5)
                        }
                    }
                HStack(spacing: 3) {
                    ForEach(Array(dayItems.prefix(3).enumerated()), id: \.offset) { _, item in
                        Circle().fill(item.color).frame(width: 5, height: 5)
                    }
                    if hasNote {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Color.secondary)
                            .frame(width: 5, height: 5)
                    }
                }
                .frame(height: 6)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(date, format: .dateTime.weekday(.wide).day().month(.wide)))
        .accessibilityValue(Text(verbatim: spokenValue))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// What the dots and markers show, for VoiceOver.
    private var spokenValue: String {
        var parts = dayItems.map(\.title)
        if hasNote { parts.append(String(localized: "Day note")) }
        if isToday { parts.insert(String(localized: "Today"), at: 0) }
        return parts.joined(separator: ", ")
    }
}
