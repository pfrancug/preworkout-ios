import Charts
import SwiftUI

/// Steps card for the Today tab: hourly bar chart when Health is
/// connected, connect prompt otherwise. Presentation only; the parent
/// owns the steps state and the Health connection flag.
struct TodayStepsCard: View {
    let isConnected: Bool
    let stepsToday: Int
    let stepsAverage: Int
    let stepsByHour: [Int: Int]
    let bigStatSize: CGFloat

    @ViewBuilder var body: some View {
        if isConnected {
            NavigationLink {
                StepsView()
            } label: {
                TodayCard("Steps") {
                    if stepsToday > 0 || stepsAverage > 0 {
                        HStack(alignment: .firstTextBaseline) {
                            Text(verbatim: stepsToday.formatted())
                                .font(.system(size: bigStatSize, weight: .heavy, design: .rounded))
                                .monospacedDigit()
                            Spacer()
                            if stepsAverage > 0 {
                                Text("avg \(stepsAverage.formatted()) / day")
                                    .font(.system(.footnote))
                                    .foregroundStyle(LV.muted)
                            }
                        }
                        stepsChart
                    } else {
                        TodayMutedText("No step data")
                    }
                }
            }
            .buttonStyle(LVPress(scale: 0.98))
        } else {
            TodayCard("Steps", chevron: false) {
                TodayMutedText("Connect the app to Apple Health in Settings to see your steps.")
                Button {
                    Task {
                        _ = await HealthSync.shared.requestAccess()
                        await HealthSync.shared.sync(reason: "connect")
                    }
                } label: {
                    Label("Connect to Apple Health", systemImage: "heart")
                        .font(.system(.subheadline, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .tint(LV.ember)
            }
        }
    }

    private var stepsChart: some View {
        let byHour = stepsByHour
        return Chart {
            ForEach(0..<24, id: \.self) { hour in
                BarMark(
                    x: .value(String(localized: "common.time"), Double(hour)),
                    y: .value(String(localized: "Steps"), byHour[hour] ?? 0)
                )
                .foregroundStyle(LV.ember.gradient)
                .cornerRadius(2)
            }
        }
        .chartXScale(domain: -0.5...23.5)
        .chartXAxis {
            AxisMarks(values: [0.0, 6.0, 12.0, 18.0]) { value in
                AxisValueLabel {
                    if let hour = value.as(Double.self) {
                        Text(verbatim: String(format: "%02d", Int(hour)))
                            .font(.system(.caption2))
                            .foregroundStyle(LV.faint)
                    }
                }
            }
        }
        .chartYAxis(.hidden)
        .frame(height: 70)
    }
}
