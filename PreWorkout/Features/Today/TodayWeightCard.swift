import Charts
import SwiftUI

/// Weight card for the Today tab: latest entry, window change and the
/// recent trend chart. Presentation only; the parent owns the diary
/// and passes the `TodayLogic` points in.
struct TodayWeightCard: View {
    let weightPoints: [TodayLogic.WeightPoint]
    let today: String
    let bigStatSize: CGFloat

    var body: some View {
        let all = weightPoints
        let windowStart = TodayLogic.weightWindowStart(now: DayString.date(from: today) ?? Date())
        let recent = TodayLogic.recentWeightPoints(all, windowStart: windowStart)
        return NavigationLink {
            WeightView()
        } label: {
            TodayCard("weight.bodyWeight") {
                if let latest = all.last {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: "\(latest.kg.short()) kg")
                            .font(.system(size: bigStatSize, weight: .heavy, design: .rounded))
                            .monospacedDigit()
                        Spacer()
                        if recent.count >= 2, let first = recent.first {
                            weightChange(latest.kg - first.kg)
                        } else if latest.day < windowStart {
                            Text(verbatim: DayString.label(latest.day))
                                .font(.system(.footnote))
                                .foregroundStyle(LV.muted)
                        }
                    }
                    if recent.count >= 2 {
                        weightChart(recent)
                    }
                } else {
                    TodayMutedText("No weight entries yet")
                }
            }
        }
        .buttonStyle(LVPress(scale: 0.98))
    }

    private func weightChange(_ delta: Double) -> some View {
        let (rounded, icon, sign) = TodayLogic.weightChange(delta)
        return HStack(spacing: 4) {
            Image(systemName: icon).accessibilityHidden(true)
            Text(verbatim: "\(sign)\(rounded.short()) kg")
                .monospacedDigit()
        }
        .font(.system(.footnote, weight: .semibold))
        .foregroundStyle(LV.muted)
    }

    private func weightChart(_ points: [TodayLogic.WeightPoint]) -> some View {
        Chart(points) { point in
            LineMark(
                x: .value(String(localized: "Date"), point.date, unit: .day),
                y: .value(String(localized: "weight.bodyWeight"), point.kg)
            )
            .interpolationMethod(.monotone)
            .foregroundStyle(LV.ice)
            PointMark(
                x: .value(String(localized: "Date"), point.date, unit: .day),
                y: .value(String(localized: "weight.bodyWeight"), point.kg)
            )
            .symbolSize(24)
            .foregroundStyle(LV.ice)
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: 56)
    }
}
