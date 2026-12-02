#if os(macOS)
import Foundation
import AppKit

/// Restores bold that AppKit's .docx importer drops. (iOS reads .docx itself in
/// `DocxReader`, which keeps bold, so this is Mac-only.)
///
/// Google Docs exports Korean runs in "Arial Unicode MS", which has no bold face
/// on macOS, so `NSAttributedString(…officeOpenXML…)` silently imports them as
/// regular text — losing exactly the words a tutor bolded. This reads the run
/// formatting straight from `word/document.xml` and re-applies bold (with a
/// Korean-capable bold font) to the matching text.
enum DocxBold {

    /// Re-applies the document's direct bold formatting to `attr`.
    static func restore(in attr: NSMutableAttributedString, docx data: Data) {
        guard let xml = try? ZipReader(data).entry(named: "word/document.xml") else { return }
        let parser = RunParser()
        let xmlParser = XMLParser(data: xml)
        xmlParser.delegate = parser
        guard xmlParser.parse() else { return }

        let string = attr.string as NSString
        var cursor = 0
        for run in parser.runs where !run.text.isEmpty {
            // Runs appear in document order, so search forward from the last match.
            let found = string.range(of: run.text, options: [],
                                     range: NSRange(location: cursor, length: string.length - cursor))
            guard found.location != NSNotFound else { continue }
            cursor = found.location + found.length
            if run.bold { embolden(attr, in: found) }
        }
    }

    private static func embolden(_ attr: NSMutableAttributedString, in range: NSRange) {
        attr.enumerateAttribute(.font, in: range) { value, sub, _ in
            let font = (value as? NSFont) ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
            if font.fontDescriptor.symbolicTraits.contains(.bold) { return }
            var bold = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
            if !bold.fontDescriptor.symbolicTraits.contains(.bold) {
                bold = NSFont(name: "AppleSDGothicNeo-Bold", size: font.pointSize)
                    ?? NSFont.boldSystemFont(ofSize: font.pointSize)
            }
            attr.addAttribute(.font, value: bold, range: sub)
        }
    }

    /// Collects each `<w:r>` run's text and whether it's directly bolded.
    private final class RunParser: NSObject, XMLParserDelegate {
        struct Run { var text = ""; var bold = false }
        private(set) var runs: [Run] = []
        private var current: Run?
        private var inRunProps = false
        private var inText = false

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            switch name {
            case "w:r": current = Run()
            case "w:rPr": inRunProps = current != nil
            case "w:b" where inRunProps:
                let val = attributes["w:val"]?.lowercased()
                current?.bold = !(val == "0" || val == "false")
            case "w:t": inText = current != nil
            default: break
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?,
                    qualifiedName: String?) {
            switch name {
            case "w:rPr": inRunProps = false
            case "w:t": inText = false
            case "w:r":
                if let current { runs.append(current) }
                current = nil
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inText { current?.text += string }
        }
    }
}
#endif
