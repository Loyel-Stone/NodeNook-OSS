import AppKit
import NodeNookCore
import Observation
import SwiftUI

// The macOS 27 CLT SDK exports a State macro without its Xcode-only plugin.
// Keep the existing public property wrapper; no runtime plugin dependency.
typealias ViewState<Value> = SwiftUI.State<Value>

enum MetricFormat {
    static func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .binary)
    }
    static func percent(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1))) + "%"
    }
}

// Keep workspace surfaces neutral across the app's independent appearance setting.
enum NookPalette {
    private static func gray(_ light: UInt8, _ dark: UInt8) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let level = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: Double(level) / 255, green: Double(level) / 255, blue: Double(level) / 255, alpha: 1)
        })
    }
    static let canvas = gray(255, 29)
    static let sidebar = gray(246, 36)
    static let surface = gray(248, 39)
    static let selection = gray(228, 64)
    static let track = gray(227, 63)
    static let meter = gray(90, 172)
}

struct NookSection<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

struct SectionHeading: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 14, weight: .semibold))
            if let subtitle {
                Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct NookColumns<Leading: View, Trailing: View>: View {
    var minimumColumnWidth: CGFloat = 300
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing
    var body: some View {
        NookColumnLayout(minimumWidth: minimumColumnWidth) { leading(); trailing() }
    }
}

// Measure against the available width, rather than a long label's unwrapped ideal width.
private struct NookColumnLayout: Layout {
    let minimumWidth: CGFloat
    private let gap: CGFloat = 24
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? (minimumWidth * 2 + gap)
        let paired = width >= minimumWidth * 2 + gap
        let columnWidth = paired ? (width - gap) / 2 : width
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height }
        return CGSize(width: width, height: paired ? (heights.max() ?? 0) : heights.reduce(0, +) + gap * CGFloat(max(heights.count - 1, 0)))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let paired = bounds.width >= minimumWidth * 2 + gap
        let width = paired ? (bounds.width - gap) / 2 : bounds.width
        var y = bounds.minY
        for (index, subview) in subviews.enumerated() {
            let height = subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            subview.place(at: CGPoint(x: bounds.minX + (paired ? CGFloat(index) * (width + gap) : 0), y: y), anchor: .topLeading,
                          proposal: ProposedViewSize(width: width, height: height))
            if !paired { y += height + gap }
        }
    }
}

struct NookTab: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @ViewState private var hovered = false
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? .primary : .secondary)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(selected ? NookPalette.selection : (hovered ? NookPalette.selection.opacity(0.45) : .clear), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct FactRow: View {
    let title: String
    let value: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }.font(.system(size: 12)).padding(.vertical, 5)
    }
}

struct ResourceMetric: View {
    let title: String
    let used: Int64
    let total: Int64
    private var fraction: Double? { total > 0 ? min(max(Double(used) / Double(total), 0), 1) : nil }
    var body: some View {
        NookSection {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    Spacer()
                    if let fraction { Text(fraction.formatted(.percent.precision(.fractionLength(0)))).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).monospacedDigit() }
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(ByteCountFormatter.string(fromByteCount: used, countStyle: .binary)).font(.system(size: 27, weight: .semibold)).monospacedDigit()
                    Text("/ " + ByteCountFormatter.string(fromByteCount: total, countStyle: .binary)).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                if let fraction {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(NookPalette.track)
                            Capsule().fill(fraction > 0.85 ? Color.orange : NookPalette.meter).frame(width: proxy.size.width * fraction)
                        }
                    }.frame(height: 5).accessibilityLabel(title).accessibilityValue(fraction.formatted(.percent))
                }
            }
        }
    }
}

// App-only preferences; fixture runs use a separate suite and never read daily preferences.
@Observable @MainActor final class AppPreferences {
    private let defaults: UserDefaults
    var language: String { didSet { defaults.set(language, forKey: "language"); L10n.language = language } }
    var appearance: String { didSet { defaults.set(appearance, forKey: "appearance") } }
    init() {
        let isolated = ProcessInfo.processInfo.environment["NODENOOK_PUBLIC_TEST_HOME"] != nil
        defaults = UserDefaults(suiteName: isolated ? "org.nodenook.public.fixture-preferences" : "org.nodenook.public.preferences")!
        language = defaults.string(forKey: "language") ?? "system"
        appearance = defaults.string(forKey: "appearance") ?? "system"
        L10n.language = language
    }
    var colorScheme: ColorScheme? { appearance == "light" ? .light : appearance == "dark" ? .dark : nil }
    var locale: Locale {
        Locale(identifier: language == "system" ? Locale.preferredLanguages.first ?? "en" : language)
    }
}
