import AppKit
import SwiftUI

/// "Grid sheet" visual language (DESIGN.md, ADR 039): a printed technical sheet. Paper or carbon
/// plate, ink, hairline grid, mono uppercase labels, one wide display numeral, and a single signal red
/// reserved for marks, warnings and the destructive confirm. Meaning never rests on the red alone.
enum Theme {
    // MARK: Palette (light / dark)

    /// Window and panel background.
    static let paper = dynamic(light: 0xE6E6E3, dark: 0x0F0F10)
    /// Raised cells (headers, selected rows). Still flat; no shadows.
    static let sheet = dynamic(light: 0xEFEFEC, dark: 0x171718)
    /// Primary text, key numbers, active strokes.
    static let ink = dynamic(light: 0x111111, dark: 0xECECE8)
    /// Secondary text. Meets 4.5:1 on paper in both modes.
    static let graphite = dynamic(light: 0x4E4E4C, dark: 0xA3A3A0)
    /// Grid lines and dividers.
    static let rule = dynamic(light: 0x9C9C98, dark: 0x3C3C3E)
    /// Gridlines inside charts, disabled outlines.
    static let faint = dynamic(light: 0xCFCFCB, dark: 0x262628)
    /// The one accent.
    static let signal = dynamic(light: 0xE5412D, dark: 0xFF523B)
    /// Text drawn on top of `signal` or `ink` fills.
    static let onInk = dynamic(light: 0xF4F4F1, dark: 0x0F0F10)

    // MARK: Strokes

    static let hairline: CGFloat = 1 / max(1, NSScreen.main?.backingScaleFactor ?? 2)
    static let line: CGFloat = 1
    static let strong: CGFloat = 1.5

    // MARK: Type

    /// Small uppercase label, letter-spaced, like the sheet's corner captions.
    static func label(_ size: CGFloat = 10) -> Font { .system(size: size, weight: .medium, design: .monospaced) }
    static func mono(_ size: CGFloat = 12, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced).monospacedDigit()
    }
    static func body(_ size: CGFloat = 13, weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }
    /// The one big numeral per screen: wide, heavy, tight.
    static func display(_ size: CGFloat = 44) -> Font { .system(size: size, weight: .black).width(.expanded) }
    static func title(_ size: CGFloat = 20) -> Font { .system(size: size, weight: .bold).width(.expanded) }

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua, .vibrantDark, .vibrantLight]).map {
                $0 == .darkAqua || $0 == .vibrantDark
            } ?? false
            let hex = isDark ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

/// User-selectable appearance; system by default.
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

// MARK: - Building blocks

/// `SYNTHETIC + OPSIS`-style caption: mono, uppercase, tracked.
struct MonoLabel: View {
    let text: String
    var size: CGFloat = 10
    var color: Color = Theme.graphite

    init(_ text: String, size: CGFloat = 10, color: Color = Theme.graphite) {
        self.text = text; self.size = size; self.color = color
    }

    var body: some View {
        Text(verbatim: text.uppercased())
            .font(Theme.label(size))
            .tracking(size * 0.12)
            .foregroundStyle(color)
            .lineLimit(1)
    }
}

/// The red asterisk mark. Decorative unless given a label.
struct SignalMark: View {
    var size: CGFloat = 12
    var accessibility: String?
    var body: some View {
        Image(systemName: "asterisk")
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(Theme.signal)
            .accessibilityHidden(accessibility == nil)
            .accessibilityLabel(accessibility ?? "")
    }
}

/// A line of the grid.
struct Rule: View {
    var axis: Axis = .horizontal
    var color: Color = Theme.rule
    var body: some View {
        Rectangle().fill(color)
            .frame(width: axis == .vertical ? Theme.hairline : nil, height: axis == .horizontal ? Theme.hairline : nil)
            .accessibilityHidden(true)
    }
}

/// One cell of the sheet: hairline frame, label in the top-left corner, optional caption bottom-right.
struct GridCell<Content: View>: View {
    var label: String?
    var caption: String?
    var mark = false
    var padding: CGFloat = 14
    /// Stretch to the row's height, so side-by-side cells share one bottom rule (pair with a vertically fixed HStack).
    var fillHeight = false
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if label != nil || mark {
                HStack(spacing: 6) {
                    if mark { SignalMark(size: 10) }
                    if let label { MonoLabel(label) }
                    Spacer(minLength: 0)
                }
            }
            content
            if let caption {
                HStack { Spacer(); MonoLabel(caption, size: 9) }
            }
        }
        .padding(padding)
        .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
        .overlay(Rectangle().strokeBorder(Theme.rule, lineWidth: Theme.hairline))
    }
}

/// The sheet header: `STORAGEHUB ——— TITLE / PART / PART ——— 2026`.
struct SheetHeader: View {
    let parts: [String]
    var trailing: String?

    var body: some View {
        HStack(spacing: 14) {
            Text("storagehub")
                .font(.system(size: 15, weight: .black).width(.expanded))
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            Rule().frame(minWidth: 12, maxWidth: 80)
            // Labels never truncate; the rules on either side give up width instead.
            HStack(spacing: 10) {
                ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                    if index > 0 { MonoLabel("/", size: 11) }
                    MonoLabel(part, size: 11, color: Theme.ink)
                }
            }
            .fixedSize()
            .layoutPriority(1)
            Rule()
            if let trailing { MonoLabel(trailing, size: 11, color: Theme.ink) }
        }
        .padding(.horizontal, 18)
        .frame(height: 44)
        .background(Theme.sheet)
        .overlay(alignment: .bottom) { Rule() }
    }
}

/// Big numeral with a mono caption under it.
struct DisplayFigure: View {
    let value: String
    var caption: String?
    var size: CGFloat = 44

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: value)
                .font(Theme.display(size))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            if let caption { MonoLabel(caption) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// `/a caption in slashes/`, the sheet's aside voice.
struct Aside: View {
    let text: String
    var body: some View {
        Text(verbatim: "/\(text)/")
            .font(Theme.body(12))
            .foregroundStyle(Theme.graphite)
    }
}

/// Capacity rail: hairline track, used portion as a strong ink bar, red tick when nearly full.
struct CapacityRail: View {
    let usedFraction: Double
    var height: CGFloat = 10

    var body: some View {
        let used = usedFraction.isFinite ? min(1, max(0, usedFraction)) : 0
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().strokeBorder(Theme.rule, lineWidth: Theme.hairline)
                Rectangle().fill(used > 0.9 ? Theme.signal : Theme.ink)
                    .frame(width: proxy.size.width * used)
                // Tick marks every 10%, like a ruler.
                ForEach(1..<10) { i in
                    Rectangle().fill(Theme.rule).frame(width: Theme.hairline, height: height / 3)
                        .offset(x: proxy.size.width * CGFloat(i) / 10, y: height / 3)
                }
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel("Disk usage")
        .accessibilityValue("\(Int(used * 100)) percent used\(used > 0.9 ? ", nearly full" : "")")
    }
}

// MARK: - Buttons

struct SheetButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, destructive, quiet }
    var kind: Kind = .primary
    var compact = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        StyledButton(configuration: configuration, kind: kind, compact: compact, enabled: enabled)
    }

    private struct StyledButton: View {
        let configuration: ButtonStyleConfiguration
        let kind: Kind
        let compact: Bool
        let enabled: Bool
        @State private var hovering = false

        var body: some View {
            let inverted = kind == .destructive || (kind == .primary && (hovering || configuration.isPressed))
            let fill: Color = kind == .destructive ? Theme.signal : (inverted ? Theme.ink : .clear)
            let text: Color = inverted ? Theme.onInk : (kind == .secondary || kind == .quiet ? Theme.graphite : Theme.ink)
            configuration.label
                .font(Theme.label(compact ? 10 : 11))
                .tracking(1)
                .textCase(.uppercase)
                .lineLimit(1)
                .padding(.horizontal, compact ? 8 : 14)
                .padding(.vertical, compact ? 4 : 7)
                .foregroundStyle(text)
                .background(fill)
                .overlay {
                    if kind != .quiet {
                        Rectangle().strokeBorder(kind == .secondary ? Theme.rule : (kind == .destructive ? Theme.signal : Theme.ink),
                                                 lineWidth: kind == .destructive ? Theme.strong : Theme.line)
                    }
                }
                .underline(kind == .quiet && hovering)
                .opacity(enabled ? (configuration.isPressed && kind == .destructive ? 0.85 : 1) : 0.4)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

extension ButtonStyle where Self == SheetButtonStyle {
    static var sheetPrimary: SheetButtonStyle { SheetButtonStyle(kind: .primary) }
    static var sheetSecondary: SheetButtonStyle { SheetButtonStyle(kind: .secondary) }
    static var sheetDestructive: SheetButtonStyle { SheetButtonStyle(kind: .destructive) }
    static var sheetQuiet: SheetButtonStyle { SheetButtonStyle(kind: .quiet) }
    static func sheet(_ kind: SheetButtonStyle.Kind, compact: Bool = true) -> SheetButtonStyle {
        SheetButtonStyle(kind: kind, compact: compact)
    }
}

// MARK: - Screen scaffold

/// Standard page in the main window: sheet header, then content on paper.
struct SheetPage<Content: View>: View {
    let parts: [String]
    var trailing: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(parts: parts, trailing: trailing ?? String(Calendar.current.component(.year, from: Date())))
            content
        }
        .background(Theme.paper)
        .foregroundStyle(Theme.ink)
    }
}

/// Empty and error states in the same voice.
struct SheetEmptyState: View {
    let title: String
    let detail: String
    var mark = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if mark { SignalMark(size: 11) }
                Text(verbatim: title).font(Theme.title(18))
            }
            Aside(text: detail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
        .overlay(Rectangle().strokeBorder(Theme.rule, style: StrokeStyle(lineWidth: Theme.hairline, dash: [4, 3])))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Controls

/// Square outline; checked draws an inner filled square (DESIGN.md "Checkboxes").
struct SheetCheckbox: View {
    @Binding var isOn: Bool
    var label: String
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button { isOn.toggle() } label: {
            ZStack {
                Rectangle().strokeBorder(enabled ? Theme.ink : Theme.rule, lineWidth: Theme.line)
                if isOn { Rectangle().fill(Theme.ink).padding(3) }
            }
            .frame(width: 14, height: 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "selected" : "not selected")
        .accessibilityAddTraits(.isToggle)
    }
}

/// Text-row tabs separated by slashes; active is ink with an underline.
struct SheetTabs<Tab: Hashable>: View {
    let tabs: [(Tab, String)]
    @Binding var selection: Tab
    var size: CGFloat = 11
    var spacing: CGFloat = 10

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(Array(tabs.enumerated()), id: \.offset) { index, item in
                if index > 0 { MonoLabel("/", size: size) }
                Button { selection = item.0 } label: {
                    VStack(spacing: 3) {
                        MonoLabel(item.1, size: size, color: selection == item.0 ? Theme.ink : Theme.graphite)
                        Rectangle().fill(selection == item.0 ? Theme.ink : .clear).frame(height: Theme.line)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == item.0 ? [.isSelected, .isButton] : .isButton)
            }
        }
    }
}

/// Label left, value right in mono, hairline beneath.
struct SheetRow<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            leading
            Spacer(minLength: 8)
            trailing
        }
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) { Rule(color: Theme.faint) }
    }
}

/// Outlined one-line banner for things like missing Full Disk Access. Never a modal.
struct SheetBanner<Actions: View>: View {
    let text: String
    var mark = true
    @ViewBuilder var actions: Actions
    var body: some View {
        HStack(spacing: 8) {
            if mark { SignalMark(size: 10) }
            Text(verbatim: text).font(Theme.body(12))
            Spacer()
            actions
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .overlay(Rectangle().strokeBorder(Theme.ink, lineWidth: Theme.line))
    }
}

/// Thin progress line, as DESIGN.md asks for scans.
struct ProgressLine: View {
    let fraction: Double
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.faint)
                Rectangle().fill(Theme.ink).frame(width: proxy.size.width * min(1, max(0, fraction.isFinite ? fraction : 0)))
            }
        }
        .frame(height: 2)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int(fraction * 100)) percent")
    }
}
