import SwiftUI

/// Row with a label and a right-aligned whole-number field (empty = nil).
/// Input is limited to `limit`: digits beyond its maximum are refused with a
/// message, and a value below its minimum is flagged under the row.
struct IntField: View {
    let title: LocalizedStringKey
    @Binding var value: Int?
    var unit: String?
    var limit: NumericLimit
    @State private var refused = false
    @FocusState private var focused: Bool

    init(_ title: LocalizedStringKey, value: Binding<Int?>, unit: String? = nil, limit: NumericLimit = Limits.generic) {
        self.title = title
        _value = value
        self.unit = unit
        self.limit = limit
    }

    private var showError: Bool {
        if refused { return true }
        guard !focused, let value else { return false }
        return !limit.contains(Double(value))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) {
                HStack(spacing: 4) {
                    TextField("–", text: Binding(
                        get: { value.map(String.init) ?? "" },
                        set: { raw in
                            let digits = String(raw.filter { $0.isASCII && $0.isNumber }.prefix(limit.maxIntegerDigits))
                            guard let parsed = Int(digits) else {
                                value = nil
                                refused = false
                                return
                            }
                            if Double(parsed) > limit.max {
                                refused = true
                            } else {
                                refused = false
                                value = parsed
                            }
                        }
                    ))
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .focused($focused)
                    .accessibilityLabel(Text(title))
                    .toolbar {
                        ToolbarItemGroup(placement: .keyboard) {
                            // Every field on screen feeds one bar: only the focused one may add to it.
                            if focused {
                                Spacer()
                                Button("common.doneButton") { focused = false }
                            }
                        }
                    }
                    if let unit { Text(unit).foregroundStyle(.secondary) }
                }
            }
            if showError {
                Text(limit.message)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }
}

/// Row with a label and a right-aligned decimal field (accepts "," and ".").
/// Same limits behaviour as `IntField`; at most two decimals.
struct DecimalField: View {
    let title: LocalizedStringKey
    @Binding var value: Double?
    var unit: String?
    var limit: NumericLimit
    @State private var text = ""
    @State private var refused = false
    @FocusState private var focused: Bool

    init(_ title: LocalizedStringKey, value: Binding<Double?>, unit: String? = nil, limit: NumericLimit = Limits.generic) {
        self.title = title
        _value = value
        self.unit = unit
        self.limit = limit
    }

    private var showError: Bool {
        if refused { return true }
        guard !focused, let value else { return false }
        return !limit.contains(value)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) {
                HStack(spacing: 4) {
                    TextField("–", text: $text)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .focused($focused)
                        .accessibilityLabel(Text(title))
                        .toolbar {
                            ToolbarItemGroup(placement: .keyboard) {
                                // Every field on screen feeds one bar: only the focused one may add to it.
                                if focused {
                                    Spacer()
                                    Button("common.doneButton") { focused = false }
                                }
                            }
                        }
                        .onChange(of: text) { oldValue, newValue in
                            // Text set from the value (appear, outside change) is not an edit.
                            if newValue == Self.format(value) {
                                refused = false
                                return
                            }
                            let cleaned = Self.sanitize(newValue, limit: limit)
                            let parsed = Self.parse(cleaned)
                            if let parsed, parsed > limit.max {
                                refused = true
                                text = Self.sanitize(oldValue, limit: limit)
                                return
                            }
                            refused = false
                            if cleaned != newValue { text = cleaned }
                            if parsed != value { value = parsed }
                        }
                    if let unit { Text(unit).foregroundStyle(.secondary) }
                }
            }
            if showError {
                Text(limit.message)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .onAppear { text = Self.format(value) }
        .onChange(of: value) { _, newValue in
            if Self.parse(text) != newValue { text = Self.format(newValue) }
        }
    }

    /// Digits and one separator only, capped to the integer digits of the limit and two decimals.
    static func sanitize(_ raw: String, limit: NumericLimit) -> String {
        var integer = "", fraction = "", separator: Character?
        for ch in raw {
            if ch.isASCII && ch.isNumber {
                if separator == nil {
                    if integer.count < limit.maxIntegerDigits { integer.append(ch) }
                } else if fraction.count < 2 {
                    fraction.append(ch)
                }
            } else if (ch == "." || ch == ","), separator == nil {
                separator = ch
            }
        }
        guard let separator else { return integer }
        return integer + String(separator) + fraction
    }

    /// nil for empty or unparsable text; never NaN or infinite.
    static func parse(_ raw: String) -> Double? {
        let cleaned = raw.replacingOccurrences(of: ",", with: ".").filter { ($0.isASCII && $0.isNumber) || $0 == "." }
        guard !cleaned.isEmpty, let number = Double(cleaned), number.isFinite else { return nil }
        return number
    }

    /// Editable text for a value. No grouping: `sanitize` reads "," and "." as
    /// the decimal separator, so "2,500" would come back as 2.5.
    static func format(_ value: Double?, locale: Locale = .autoupdatingCurrent) -> String {
        guard let value, value.isFinite else { return "" }
        let style = FloatingPointFormatStyle<Double>(locale: locale)
            .precision(.fractionLength(0...2))
            .grouping(.never)
        let text = value.formatted(style)
        // Locales with their own digits: the field only accepts ASCII ones.
        if text.contains(where: { $0.isNumber && !$0.isASCII }) {
            return value.formatted(style.locale(Locale(identifier: "en_US_POSIX")))
        }
        return text
    }
}
extension Binding where Value == String? {
    /// Treats "" as nil (nullable text fields of the API).
    var orEmpty: Binding<String> {
        Binding<String>(
            get: { wrappedValue ?? "" },
            set: { wrappedValue = $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        )
    }
}

/// Inline error / info footer used by forms.
struct ErrorText: View {
    let message: String
    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.red)
            .font(.footnote)
    }
}

/// Persistent bottom save bar for form sheets: the primary action stays
/// reachable with the thumb while the form scrolls. `message` explains why
/// the button is disabled (the easy-round pattern: a disabled save never
/// sits unexplained next to the fields it depends on).
struct BottomSaveBar: View {
    let title: LocalizedStringKey
    var message: String?
    var isEnabled = true
    var isSaving = false
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let message, !message.isEmpty {
                Text(verbatim: message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Button(action: action) {
                HStack(spacing: 8) {
                    if isSaving {
                        ProgressView().tint(.white)
                    } else {
                        Text(title).bold()
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: 52)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!isEnabled || isSaving)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemBackground))
    }
}

extension View {
    /// Pins `BottomSaveBar` to the bottom safe area of a form.
    func bottomSaveBar(
        title: LocalizedStringKey,
        message: String? = nil,
        isEnabled: Bool = true,
        isSaving: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            BottomSaveBar(title: title, message: message, isEnabled: isEnabled, isSaving: isSaving, action: action)
        }
    }
}

/// Small rounded tag (e.g. "Aktywny", "Własne").
struct Tag: View {
    let text: Text
    var color: Color = .accentColor

    init(_ key: LocalizedStringKey, color: Color = .accentColor) {
        text = Text(key)
        self.color = color
    }

    init(resource: LocalizedStringResource, color: Color = .accentColor) {
        text = Text(resource)
        self.color = color
    }

    var body: some View {
        text
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

/// Marker for a record the server kept alongside a divergent twin
/// (`syncConflictAt` set). The badge itself is display only; tapping the
/// owning row opens the resolution sheet where a pair is loaded.
struct SyncConflictBadge: View {
    var body: some View {
        Tag("Sync conflict", color: LV.gold)
            .accessibilityLabel(Text("Sync conflict"))
    }
}

extension View {
    /// A Done button above the keyboard, for multi-line fields: their Return
    /// key adds a line, so nothing else closes the keyboard.
    func keyboardDone() -> some View {
        modifier(KeyboardDone())
    }
}

private struct KeyboardDone: ViewModifier {
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    if focused {
                        Spacer()
                        Button("common.doneButton") { focused = false }
                    }
                }
            }
    }
}
