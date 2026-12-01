import SwiftUI
#if canImport(AppKit)
import AppKit
typealias PlatformColor = NSColor
#else
import UIKit
typealias PlatformColor = UIColor
#endif

/// Read-only rich-text viewer backed by `NSTextView` (macOS) / `UITextView`
/// (iOS). Renders the RTF stored on a `StudyDocument` (`formattedData`) so the
/// source formatting — bold, italics, headings, lists — is preserved on screen.
/// It manages its own scrolling, so it should not be nested inside a SwiftUI
/// `ScrollView`.
///
/// Imported RTF usually hard-codes near-black body text, which is unreadable on
/// a dark background. `RichText.normalize` remaps that default body color to
/// the adaptive label color (keeping genuinely colored highlights) and
/// optionally scales the font — so the same note reads well in light and dark
/// mode and at any text size.
enum RichText {
    static func attributed(from data: Data, fontScale: CGFloat) -> NSAttributedString? {
        guard let attr = try? NSAttributedString(
            data: data,
            options: [.documentType: NSAttributedString.DocumentType.rtf],
            documentAttributes: nil
        ) else { return nil }
        return normalize(attr, fontScale: fontScale)
    }

    private static var labelColor: PlatformColor {
        #if canImport(AppKit)
        return .labelColor
        #else
        return .label
        #endif
    }

    /// Remap default body text to the adaptive label color and scale fonts.
    private static func normalize(_ attr: NSAttributedString, fontScale: CGFloat) -> NSAttributedString {
        let m = NSMutableAttributedString(attributedString: attr)
        let full = NSRange(location: 0, length: m.length)
        m.enumerateAttribute(.foregroundColor, in: full) { value, range, _ in
            if isBodyColor(value as? PlatformColor) {
                m.addAttribute(.foregroundColor, value: labelColor, range: range)
            }
        }
        // Imported documents often carry an opaque white page background per run.
        m.removeAttribute(.backgroundColor, range: full)
        if fontScale != 1 {
            m.enumerateAttribute(.font, in: full) { value, range, _ in
                guard let font = value as? PlatformFont else { return }
                m.addAttribute(.font, value: font.withSize(font.pointSize * fontScale), range: range)
            }
        }
        return m
    }

    /// True when a run's color is missing or a near-black / low-saturation gray —
    /// i.e. ordinary body text that should follow the system label color rather
    /// than staying black on a dark background. Saturated or bright colors (real
    /// highlights) are left untouched.
    private static func isBodyColor(_ color: PlatformColor?) -> Bool {
        guard let color else { return true }
        #if canImport(AppKit)
        guard let rgb = color.usingColorSpace(.deviceRGB) else { return true }
        return rgb.saturationComponent < 0.15 && rgb.brightnessComponent < 0.4
        #else
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        guard color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else { return true }
        return saturation < 0.15 && brightness < 0.4
        #endif
    }
}

#if os(macOS)
struct RichTextView: NSViewRepresentable {
    let data: Data
    /// Multiplies every font size, for the reader's text-size controls.
    var fontScale: CGFloat = 1
    /// Draw a solid document-like background instead of letting the window
    /// color show through. Gives the note a "paper" surface.
    var paper: Bool = false

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.isEditable = false
        textView.isSelectable = true
        textView.textContainerInset = NSSize(width: 20, height: 20)
        // Wrap to the view width rather than scrolling horizontally.
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        configureBackground(scrollView, textView)
        apply(to: textView, coordinator: context.coordinator)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        configureBackground(scrollView, textView)
        apply(to: textView, coordinator: context.coordinator)
    }

    func makeCoordinator() -> RichTextCoordinator { RichTextCoordinator() }

    private func configureBackground(_ scrollView: NSScrollView, _ textView: NSTextView) {
        scrollView.drawsBackground = paper
        scrollView.backgroundColor = paper ? .textBackgroundColor : .clear
        textView.drawsBackground = paper
        textView.backgroundColor = paper ? .textBackgroundColor : .clear
    }

    private func apply(to textView: NSTextView, coordinator: RichTextCoordinator) {
        // Re-parsing RTF on every SwiftUI update is wasteful and resets the
        // scroll position; only do it when the content or scale changed.
        guard coordinator.needsUpdate(data: data, fontScale: fontScale),
              let attr = RichText.attributed(from: data, fontScale: fontScale) else { return }
        textView.textStorage?.setAttributedString(attr)
    }
}
#else
struct RichTextView: UIViewRepresentable {
    let data: Data
    var fontScale: CGFloat = 1
    var paper: Bool = false

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.alwaysBounceVertical = true
        textView.textContainerInset = UIEdgeInsets(top: 20, left: 16, bottom: 28, right: 16)
        textView.textContainer.lineFragmentPadding = 0
        textView.adjustsFontForContentSizeCategory = false
        apply(to: textView, coordinator: context.coordinator)
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        apply(to: textView, coordinator: context.coordinator)
    }

    func makeCoordinator() -> RichTextCoordinator { RichTextCoordinator() }

    private func apply(to textView: UITextView, coordinator: RichTextCoordinator) {
        textView.backgroundColor = paper ? .systemBackground : .clear
        guard coordinator.needsUpdate(data: data, fontScale: fontScale),
              let attr = RichText.attributed(from: data, fontScale: fontScale) else { return }
        textView.attributedText = attr
    }
}
#endif

/// Remembers what was last rendered so updates can be skipped.
final class RichTextCoordinator {
    private var lastData: Data?
    private var lastScale: CGFloat = 0

    func needsUpdate(data: Data, fontScale: CGFloat) -> Bool {
        if lastData == data, lastScale == fontScale { return false }
        lastData = data
        lastScale = fontScale
        return true
    }
}
