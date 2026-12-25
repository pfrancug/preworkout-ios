import SwiftUI

/// Tap = one step, hold = repeat. Unlike a Button it gives up as soon as the
/// finger moves more than a few points, so a swipe that starts on − / +
/// never changes the value (the stage swipe still sees the drag).
struct StepPress: ViewModifier {
    var enabled = true
    let action: () -> Void
    @State private var pressed = false
    @State private var cancelled = false
    @State private var repeated = false
    @State private var repeatTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .scaleEffect(pressed ? 0.88 : 1)
            .animation(.snappy(duration: 0.15), value: pressed)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        guard enabled else { return }
                        if !pressed && !cancelled {
                            pressed = true
                            repeated = false
                            startRepeat()
                        }
                        if hypot(g.translation.width, g.translation.height) > 10 {
                            cancel()
                        }
                    }
                    .onEnded { _ in
                        let fire = pressed && !cancelled && !repeated && enabled
                        cancel()
                        cancelled = false
                        if fire { action() }
                    }
            )
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if enabled { action() } }
    }

    private func startRepeat() {
        repeatTask?.cancel()
        repeatTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            while !Task.isCancelled && pressed && !cancelled {
                repeated = true
                action()
                try? await Task.sleep(for: .milliseconds(90))
            }
        }
    }

    private func cancel() {
        if pressed { cancelled = true }
        pressed = false
        repeatTask?.cancel()
        repeatTask = nil
    }
}

extension View {
    func stepPress(enabled: Bool = true, action: @escaping () -> Void) -> some View {
        modifier(StepPress(enabled: enabled, action: action))
    }
}

/// Round glass − / +: tap = one step, hold = repeat. `hit` is the touch target
/// (bigger than the circle), so it is easy to hit without touching the number.
struct LVStepButton: View {
    let up: Bool
    var size: CGFloat = 52
    var hit: CGFloat? = nil
    var disabled = false
    /// VoiceOver field name; nil keeps the generic Więcej/Mniej label.
    var fieldLabel: Text? = nil
    /// VoiceOver value: the field's current value next to this stepper.
    var fieldValue: String? = nil
    let action: () -> Void

    var body: some View {
        Image(systemName: up ? "plus" : "minus")
            .font(.system(.body, weight: .bold))
            .foregroundStyle(LV.text)
            .frame(width: size, height: size)
            .lvGlass(Circle())
            .frame(width: max(size, hit ?? size), height: max(size, hit ?? size))
            .stepPress(enabled: !disabled, action: action)
            .opacity(disabled ? 0.35 : 1)
            .accessibilityLabel(fieldLabel ?? Text(up ? "More" : "Less"))
            .accessibilityValue(Text(verbatim: fieldValue ?? ""))
            .accessibilityHint(Text(up ? "Increases value" : "Decreases value"))
    }
}

/// Big gradient number whose digits roll when it changes. The gradient is
/// masked by a plain text instead of being its foreground style, which cut the
/// rolling digits off at the glyph edges; the mask also fades the top and
/// bottom of the line, outside the resting digits. Takes the space of the text.
struct LVHeroNumber: View {
    let text: String
    let size: CGFloat

    var body: some View {
        number
            .hidden()
            .overlay {
                LV.heroGradient.mask {
                    number.mask {
                        LinearGradient(stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: 0.14),
                            .init(color: .black, location: 0.86),
                            .init(color: .clear, location: 1),
                        ], startPoint: .top, endPoint: .bottom)
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: text))
    }

    private var number: some View {
        Text(verbatim: text)
            .font(.system(size: size, weight: .black, design: .rounded))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.4)
            .contentTransition(.numericText())
    }
}

/// Big number dial: − value +. Reps etc.: dragging sideways over the number
/// scrubs it. Time fields: tap the number for hour · minute · second wheels.
struct NumberDial: View {
    let field: SetField
    @Binding var set: WorkoutSet
    @ScaledMetric(relativeTo: .largeTitle) private var dialSize: CGFloat = 76
    @State private var dragSteps = 0
    @State private var wheels = false

    private var isTime: Bool { field == .hold || field == .duration }

    var body: some View {
        let value = field.get(set)
        VStack(spacing: 6) {
            Text(field.title).lvCaps()
            HStack(spacing: 10) {
                LVStepButton(up: false, hit: 60, disabled: value == nil || (value ?? 0) <= field.range.lowerBound, fieldLabel: Text(field.title), fieldValue: field.display(value)) { step(false) }
                number(value)
                LVStepButton(up: true, hit: 60, disabled: (value ?? 0) >= field.range.upperBound, fieldLabel: Text(field.title), fieldValue: field.display(value)) { step(true) }
            }
            if isTime {
                if wheels {
                    DurationWheel(seconds: Binding(
                        get: { field.get(set) ?? 0 },
                        set: { v in field.put(v > 0 ? v : nil, into: &set) }
                    ))
                    .colorScheme(.dark)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                } else {
                    Text("Tap the time to set hours, minutes and seconds")
                        .font(.system(.caption)).foregroundStyle(LV.faint)
                }
            }
        }
        .sensoryFeedback(.selection, trigger: field.get(set))
    }

    @ViewBuilder
    private func number(_ value: Double?) -> some View {
        let text = LVHeroNumber(text: field.display(value), size: dialSize)
            .frame(minWidth: 120)
            .contentShape(Rectangle())
        if isTime {
            text.onTapGesture { withAnimation(LV.spring) { wheels.toggle() } }
                .accessibilityAddTraits(.isButton)
        } else {
            text.gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { g in
                        let steps = (g.translation.width / 18).safeInt
                        while dragSteps < steps { dragSteps += 1; step(true) }
                        while dragSteps > steps { dragSteps -= 1; step(false) }
                    }
                    .onEnded { _ in dragSteps = 0 }
            )
        }
    }

    private func step(_ up: Bool) {
        withAnimation(.snappy) { field.bump(&set, up: up) }
    }
}

/// Compact − value + capsule (secondary numbers: weight, RPE, RIR…).
struct LVInlineStepper: View {
    let field: SetField
    @Binding var set: WorkoutSet
    var showTitle = true

    var body: some View {
        let value = field.get(set)
        HStack(spacing: 0) {
            let canDown = !(value == nil || (value ?? 0) <= field.range.lowerBound)
            Image(systemName: "minus").frame(width: 48, height: 48)
                .stepPress(enabled: canDown) { withAnimation(.snappy) { field.bump(&set, up: false) } }
                .opacity(canDown ? 1 : 0.35)
                .accessibilityLabel(Text(field.title))
                .accessibilityValue(Text(verbatim: field.display(value)))
                .accessibilityHint(Text("Decreases value"))
            VStack(spacing: 0) {
                Text(verbatim: field == .weight ? "\(field.display(value ?? 0)) kg" : field.display(value))
                    .font(.system(.body, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                if showTitle {
                    Text(field.title).font(.system(.caption2, weight: .medium)).foregroundStyle(LV.faint)
                }
            }
            .frame(minWidth: 72)
            let canUp = (value ?? 0) < field.range.upperBound
            Image(systemName: "plus").frame(width: 48, height: 48)
                .stepPress(enabled: canUp) { withAnimation(.snappy) { field.bump(&set, up: true) } }
                .opacity(canUp ? 1 : 0.35)
                .accessibilityLabel(Text(field.title))
                .accessibilityValue(Text(verbatim: field.display(value)))
                .accessibilityHint(Text("Increases value"))
        }
        .font(.system(.subheadline, weight: .bold))
        .foregroundStyle(LV.text)
        .lvGlass(Capsule())
        .sensoryFeedback(.selection, trigger: field.get(set))
    }
}
