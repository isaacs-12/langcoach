import SwiftUI

/// Centralized look & feel for Lang Coach.
enum Theme {
    static let accent = Color(red: 0.30, green: 0.42, blue: 0.95)
    static let accentSoft = Color(red: 0.55, green: 0.45, blue: 0.98)
    static let success = Color(red: 0.20, green: 0.70, blue: 0.45)
    static let warning = Color(red: 0.95, green: 0.62, blue: 0.18)
    static let danger = Color(red: 0.90, green: 0.30, blue: 0.35)

    static let brandGradient = LinearGradient(
        colors: [accent, accentSoft],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let corner: CGFloat = 16
    static let cornerLarge: CGFloat = 22
}

/// A soft, warm backdrop for the practice screens: the standard window
/// background lifted by a faint brand-tinted glow at the top. Adaptive to
/// light/dark since it only layers low-opacity accent over the system fill.
struct PracticeBackground: View {
    var body: some View {
        Rectangle()
            .fill(.background)
            .overlay(alignment: .top) {
                Theme.brandGradient
                    .opacity(0.07)
                    .frame(height: 320)
                    .frame(maxWidth: .infinity)
                    .blur(radius: 70)
                    .offset(y: -60)
            }
            .ignoresSafeArea()
    }
}

/// A gradient-filled, app-style rounded icon tile with a soft brand shadow.
/// The shared building block for heros, empty states, and pane headers.
struct IconTile: View {
    var systemImage: String
    var size: CGFloat = 44
    /// When true, adds a diffuse glow halo behind the tile (for large hero uses).
    var glow: Bool = false

    var body: some View {
        ZStack {
            if glow {
                Circle()
                    .fill(Theme.brandGradient)
                    .frame(width: size * 1.3, height: size * 1.3)
                    .opacity(0.18)
                    .blur(radius: size * 0.19)
            }
            RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                .fill(Theme.brandGradient)
                .frame(width: size, height: size)
                .shadow(color: Theme.accent.opacity(0.35), radius: size * 0.22, y: size * 0.11)
            Image(systemName: systemImage)
                .font(.system(size: size * 0.45, weight: .medium))
                .foregroundStyle(.white)
        }
    }
}

/// The friendly hero used at the top of each practice setup screen: a
/// gradient-filled app-style icon tile with a soft glow, a rounded title,
/// and a supporting line.
struct SetupHero: View {
    var systemImage: String
    var title: String
    var subtitle: String

    var body: some View {
        VStack(spacing: 16) {
            IconTile(systemImage: systemImage, size: 74, glow: true)
            Text(title)
                .font(.system(.title, design: .rounded).weight(.bold))
            Text(subtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .frame(maxWidth: 420)
        }
    }
}

/// A compact pane header: a small gradient icon tile beside a rounded title and
/// optional subtitle. Used at the top of the Library and Flashcards detail panes.
struct PaneHeader<Trailing: View>: View {
    var systemImage: String
    var title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        // One row when the whole title and the buttons fit; otherwise the buttons
        // drop below the title (a phone), instead of squeezing both until button
        // labels wrap letter by letter and the title is cut to "Travel…".
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                titleBlock(titleLines: 1)
                Spacer(minLength: 8)
                buttons
            }
            VStack(alignment: .leading, spacing: 12) {
                titleBlock(titleLines: 2)
                buttons
            }
        }
    }

    private func titleBlock(titleLines: Int) -> some View {
        HStack(spacing: 12) {
            IconTile(systemImage: systemImage, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(.title2, design: .rounded).weight(.bold))
                    .lineLimit(titleLines)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(titleLines)
                }
            }
        }
    }

    private var buttons: some View {
        // fixedSize keeps each label on one line. (Not .lineLimit(1): that is
        // environment, and would leak into popovers the buttons present.)
        HStack(spacing: 10) {
            trailing()
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// A small uppercase section label for grouped form rows.
struct FieldLabel: View {
    var text: String
    var body: some View {
        Text(text.uppercased())
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .tracking(0.5)
    }
}

/// A custom capsule "segmented" control with a gradient thumb that glides
/// between options — friendlier and more animated than `.pickerStyle(.segmented)`.
struct PillPicker<T: Hashable>: View {
    var items: [T]
    @Binding var selection: T
    var label: (T) -> String
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 3) {
            ForEach(items, id: \.self) { item in
                let isSelected = item == selection
                Text(label(item))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(Theme.brandGradient)
                                .matchedGeometryEffect(id: "pillThumb", in: ns)
                                .shadow(color: Theme.accent.opacity(0.35), radius: 6, y: 2)
                        }
                    }
                    .contentShape(Capsule())
                    .onTapGesture {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.72)) {
                            selection = item
                        }
                    }
            }
        }
        .padding(4)
        .background(Color.primary.opacity(0.05), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.05), lineWidth: 1))
    }
}

/// A soft, rounded surface used for cards and panels.
struct CardSurface: ViewModifier {
    var padding: CGFloat = 20
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.05), radius: 10, y: 4)
    }
}

extension View {
    func cardSurface(padding: CGFloat = 20) -> some View {
        modifier(CardSurface(padding: padding))
    }
}

/// A prominent, gradient-filled primary action button style.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.headline, design: .rounded))
            .foregroundStyle(.white)
            .padding(.vertical, 12)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity)
            .background(
                Theme.brandGradient.opacity(isEnabled ? 1 : 0.4),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .shadow(color: Theme.accent.opacity(isEnabled ? 0.3 : 0), radius: 12, y: 5)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var primary: PrimaryButtonStyle { PrimaryButtonStyle() }
}

/// A reusable empty-state / call-to-action view.
struct CalloutView: View {
    var systemImage: String
    var title: String
    var message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var secondaryActionTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 16) {
            IconTile(systemImage: systemImage, size: 64, glow: true)
                .padding(.bottom, 2)
            Text(title)
                .font(.system(.title3, design: .rounded).weight(.semibold))
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .frame(maxWidth: 360)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(Theme.accent)
                    .padding(.top, 4)
            }
            if let secondaryActionTitle, let secondaryAction {
                Button(secondaryActionTitle, action: secondaryAction)
                    .buttonStyle(.borderless)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}

/// A simple wrapping layout: lays subviews left-to-right and wraps to the next
/// line when they run out of width. Used for variable-width theme chips/pills.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, maxWidth: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, offset) in arrange(subviews, maxWidth: bounds.width).offsets {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + offset.x, y: bounds.minY + offset.y),
                proposal: .unspecified
            )
        }
    }

    private func arrange(_ subviews: Subviews, maxWidth: CGFloat) -> (size: CGSize, offsets: [(Int, CGPoint)]) {
        var offsets: [(Int, CGPoint)] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            // The 1pt slack keeps a row that exactly fit when measured from
            // wrapping when it's placed in pixel-rounded bounds.
            if x > 0, x + size.width > maxWidth + 1 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            offsets.append((index, CGPoint(x: x, y: y)))
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: widest, height: y + rowHeight), offsets)
    }
}

/// A small pill-shaped stat badge.
struct StatBadge: View {
    var value: String
    var label: String
    var tint: Color

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(.title2, design: .rounded).weight(.bold).monospacedDigit())
                .foregroundStyle(tint)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(minWidth: 66)
        .padding(.vertical, 11)
        .padding(.horizontal, 14)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(tint.opacity(0.14), lineWidth: 1))
    }
}

// MARK: - Shared practice controls

/// Speaks a Korean string with the on-device voice.
struct SpeakButton: View {
    var text: String
    var size: Font = .body

    var body: some View {
        Button {
            Speaker.shared.speak(text)
        } label: {
            Image(systemName: "speaker.wave.2.fill")
                .font(size)
                .foregroundStyle(Theme.accent)
                .padding(6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Hear it")
        .accessibilityLabel("Hear it spoken")
    }
}

/// A slim banner explaining why AI coaching is unavailable or degraded right
/// now — and what still works — shown at the top of AI-backed screens.
struct AIStatusBanner: View {
    @Environment(Coach.self) private var coach
    @Environment(AppNavigator.self) private var navigator

    var body: some View {
        if coach.needsConsent {
            row(icon: "hand.raised", tint: Theme.warning,
                text: "AI coaching is off until you allow Lang Coach to send your practice to \(coach.providerKind.displayName).",
                action: ("Review", { coach.isShowingSetup = true }))
        } else {
            status
        }
    }

    @ViewBuilder
    private var status: some View {
        switch coach.readiness {
        case .ready:
            EmptyView()
        case .onDevice:
            if coach.providerKind == .onDevice {
                row(icon: "iphone.gen3", tint: Theme.accent,
                    text: "Using basic on-device AI. A free Gemini key gives much better Korean.",
                    action: ("Upgrade", { coach.isShowingSetup = true }))
            } else if coach.isOnDeviceForAllowance {
                row(icon: "hourglass", tint: Theme.accent,
                    text: "\(coach.hosted.spentNotice), so replies come from on-device AI and are simpler.",
                    action: nil)
            } else {
                row(icon: "iphone.gen3", tint: Theme.accent,
                    text: "Offline — using on-device AI. Replies are simpler than usual.",
                    action: nil)
            }
        case .offline:
            row(icon: "wifi.slash", tint: Theme.warning,
                text: "You're offline, so AI coaching is paused. Flashcards, drills and saved sentences still work.",
                action: nil)
        case .notConfigured:
            row(icon: "sparkles", tint: Theme.warning,
                text: "Set up AI coaching to chat and get graded feedback.",
                action: ("Set up", { coach.isShowingSetup = true }))
        }
    }

    private func row(icon: String, tint: Color, text: String, action: (String, () -> Void)?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text).font(.footnote).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let action {
                Button(action.0, action: action.1)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal).padding(.vertical, 9)
        .frame(maxWidth: .infinity)
        .background(tint.opacity(0.12))
    }
}

/// An equal-width action tile — icon over a short label — for a row of a
/// screen's main actions on a phone (like the Contacts / Maps action bar).
/// Give the label a `Label`; `prominent` fills it with the accent.
struct ActionTileStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        Tile(configuration: configuration, prominent: prominent)
    }

    private struct Tile: View {
        let configuration: Configuration
        let prominent: Bool
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .labelStyle(TileLabelStyle())
                .foregroundStyle(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(Theme.accent))
                .frame(maxWidth: .infinity, minHeight: 58)
                .background(
                    prominent ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.accent.opacity(0.1)),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private struct TileLabelStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            VStack(spacing: 5) {
                configuration.icon.font(.system(size: 18, weight: .medium)).frame(height: 20)
                configuration.title.font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 6)
        }
    }
}

/// A pill-shaped chip button. Filled with the accent when selected.
struct ChipStyle: ButtonStyle {
    var selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .padding(.vertical, 6)
            .padding(.horizontal, 12)
            .background(
                selected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Color.primary.opacity(0.07)),
                in: Capsule()
            )
            .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// A rounded text-field look shared by the practice screens.
struct SoftFieldStyle: ViewModifier {
    var corner: CGFloat = 11

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .padding(.vertical, 10).padding(.horizontal, 13)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
    }
}

extension View {
    func softField(corner: CGFloat = 11) -> some View { modifier(SoftFieldStyle(corner: corner)) }
}

/// The close button + title + trailing content bar used by full-screen sessions.
struct SessionTopBar<Trailing: View>: View {
    var title: String
    var subtitle: String
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
                    .font(.title2)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close")
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding()
    }
}

// MARK: - Brand mark

/// The blue half of a taegeuk: the lower half-disc with the S-curve cut into it.
private struct TaegeukBlue: Shape {
    func path(in rect: CGRect) -> Path {
        let r = min(rect.width, rect.height) / 2
        let c = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        path.move(to: CGPoint(x: c.x - r, y: c.y))
        // Note: with SwiftUI's flipped y-axis, `clockwise: true` sweeps toward
        // decreasing angles.
        path.addArc(center: c, radius: r, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
        path.addArc(center: CGPoint(x: c.x + r / 2, y: c.y), radius: r / 2,
                    startAngle: .degrees(0), endAngle: .degrees(180), clockwise: true)
        path.addArc(center: CGPoint(x: c.x - r / 2, y: c.y), radius: r / 2,
                    startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
        path.closeSubpath()
        return path
    }
}

/// The app's mark, drawn to match the app icon: the letter ㅎ with a taegeuk
/// (the red-and-blue circle of the Korean flag) as its ring.
struct BrandMark: View {
    var size: CGFloat = 40

    private static let ink = Color(red: 0.10, green: 0.11, blue: 0.17)
    private static let paper = Color(red: 0.98, green: 0.98, blue: 0.97)
    private static let red = Color(red: 0.80, green: 0.18, blue: 0.23)
    private static let blue = Color(red: 0.0, green: 0.28, blue: 0.63)

    var body: some View {
        // Proportions follow the 1024-pt icon artwork.
        let unit = size / 1024
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                .fill(Self.paper)
            Capsule().fill(Self.ink)
                .frame(width: 268 * unit, height: 104 * unit)
                .position(x: 512 * unit, y: 236 * unit)
            Capsule().fill(Self.ink)
                .frame(width: 548 * unit, height: 104 * unit)
                .position(x: 512 * unit, y: 392 * unit)
            ZStack {
                Circle().fill(Self.red)
                TaegeukBlue().fill(Self.blue)
            }
            .rotationEffect(.degrees(33))
            .frame(width: 392 * unit, height: 392 * unit)
            .position(x: 512 * unit, y: 652 * unit)
        }
        .frame(width: size, height: size)
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .accessibilityHidden(true)
    }
}
