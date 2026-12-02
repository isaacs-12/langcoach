import Foundation
import Compression
#if os(macOS)
import AppKit

/// Restores bold that AppKit's .docx importer drops.
///
/// Google Docs exports Korean runs in "Arial Unicode MS", which has no bold face
/// on macOS, so `NSAttributedString(…officeOpenXML…)` silently imports them as
/// regular text — losing exactly the words a tutor bolded. This reads the run
/// formatting straight from `word/document.xml` and re-applies bold (with a
/// Korean-capable bold font) to the matching text.
enum DocxBold {

    /// Re-applies the document's direct bold formatting to `attr`.
    static func restore(in attr: NSMutableAttributedString, docx data: Data) {
        guard let xml = ZipReader.entry(named: "word/document.xml", in: data) else { return }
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

/// Just enough ZIP reading to pull one entry out of a .docx (stored or
/// deflated entries; no ZIP64, encryption, or spanning — which .docx never uses).
enum ZipReader {
    static func entry(named target: String, in zip: Data) -> Data? {
        let bytes = [UInt8](zip)
        func u16(_ o: Int) -> Int { o + 1 < bytes.count ? Int(bytes[o]) | Int(bytes[o + 1]) << 8 : 0 }
        func u32(_ o: Int) -> Int { o + 3 < bytes.count ? u16(o) | u16(o + 2) << 16 : 0 }

        // End-of-central-directory record: scan back past an optional comment.
        guard bytes.count >= 22 else { return nil }
        var eocd = -1
        for o in stride(from: bytes.count - 22, through: max(0, bytes.count - 22 - 65_535), by: -1)
        where u32(o) == 0x0605_4B50 {
            eocd = o
            break
        }
        guard eocd >= 0 else { return nil }

        var p = u32(eocd + 16)
        for _ in 0..<u16(eocd + 10) {
            guard u32(p) == 0x0201_4B50 else { return nil }
            let method = u16(p + 10)
            let compressedSize = u32(p + 20)
            let size = u32(p + 24)
            let nameLength = u16(p + 28)
            let next = p + 46 + nameLength + u16(p + 30) + u16(p + 32)
            let name = String(decoding: bytes[(p + 46)..<min(p + 46 + nameLength, bytes.count)], as: UTF8.self)
            if name == target {
                let local = u32(p + 42)
                guard u32(local) == 0x0403_4B50 else { return nil }
                let start = local + 30 + u16(local + 26) + u16(local + 28)
                guard start + compressedSize <= bytes.count else { return nil }
                let payload = Array(bytes[start..<(start + compressedSize)])
                switch method {
                case 0: return Data(payload)
                case 8: return inflate(payload, size: size)
                default: return nil
                }
            }
            p = next
        }
        return nil
    }

    /// Raw DEFLATE (Apple's COMPRESSION_ZLIB is headerless RFC 1951, as ZIP uses).
    private static func inflate(_ input: [UInt8], size: Int) -> Data? {
        guard size > 0 else { return Data() }
        var output = [UInt8](repeating: 0, count: size)
        let written = compression_decode_buffer(&output, size, input, input.count, nil, COMPRESSION_ZLIB)
        return written == size ? Data(output) : nil
    }
}
