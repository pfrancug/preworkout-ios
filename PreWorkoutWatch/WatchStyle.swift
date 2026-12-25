import SwiftUI

/// Watch-side mirror of the live-workout visual language
/// (`PreWorkout/Features/Live/LiveStyle.swift`). Duplicated instead of
/// shared because the watch target links neither `Shared/` nor the phone
/// sources; values are copied 1:1 from `LV` so both surfaces read as the
/// same product. Deliberately smaller than the phone set: the watch only
/// needs the near-black stage, one glass card, the mood accents and the
/// caps eyebrow.
enum WV {
    /// OLED stage: true black, so only the content lights up.
    static let bg = Color.black
    static let card = Color.white.opacity(0.06)
    static let stroke = Color.white.opacity(0.08)
    static let text = Color(red: 245 / 255, green: 245 / 255, blue: 247 / 255)
    static let muted = Color(red: 235 / 255, green: 235 / 255, blue: 245 / 255).opacity(0.58)
    static let faint = Color(red: 235 / 255, green: 235 / 255, blue: 245 / 255).opacity(0.55)
    static let ember = Color(red: 1, green: 107 / 255, blue: 53 / 255)
    static let flame = Color(red: 1, green: 45 / 255, blue: 111 / 255)
    static let gold = Color(red: 1, green: 179 / 255, blue: 64 / 255)
    static let ice = Color(red: 90 / 255, green: 200 / 255, blue: 250 / 255)
    static let violet = Color(red: 139 / 255, green: 92 / 255, blue: 246 / 255)
    static let lime = Color(red: 52 / 255, green: 211 / 255, blue: 153 / 255)

    /// Token-equivalent rhythm shared by every watch surface.
    static let gap: CGFloat = 10
    static let innerGap: CGFloat = 6
    static let pad: CGFloat = 8
    /// 44 pt-class minimum for the primary action.
    static let hit: CGFloat = 44
}

extension View {
    /// Small uppercase label with wide tracking (`.lv-caps` on the phone).
    func wvCaps(_ color: Color = WV.muted) -> some View {
        font(.system(.caption2, weight: .semibold))
            .tracking(1.2)
            .textCase(.uppercase)
            .foregroundStyle(color)
    }

    /// Glass surface (`.lv-glass` on the phone), tuned for a small screen:
    /// a thin system material over the near-black stage plus a hairline
    /// stroke, no drop shadows (they cost legibility on OLED).
    func wvGlass<S: Shape>(_ shape: S) -> some View {
        background(Material.ultraThinMaterial.opacity(0.22), in: shape)
            .background(WV.card, in: shape)
            .overlay(shape.stroke(WV.stroke, lineWidth: 1))
    }
}
