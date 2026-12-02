#if os(iOS)
import Foundation
import UIKit

/// Reads Word (.docx) files on iPhone, where `NSAttributedString` has no Office
/// importer. A .docx is a ZIP archive; this pulls `word/document.xml` out of it
/// (via `ZipReader`) and keeps paragraphs, bold runs (bold = "remember this" for
/// the distiller) and headings. The Mac uses AppKit's richer importer instead.
enum DocxReader {
    enum ReadError: Error { case notADocx }

    static func read(_ data: Data) throws -> NSAttributedString {
        guard let xml = ZipReader.entry(named: "word/document.xml", in: data) else {
            throw ReadError.notADocx
        }
        let parser = XMLParser(data: xml)
        let builder = DocumentBuilder()
        parser.delegate = builder
        guard parser.parse() else { throw parser.parserError ?? ReadError.notADocx }
        return builder.result
    }
}

// MARK: - document.xml → attributed string

private final class DocumentBuilder: NSObject, XMLParserDelegate {
    private let output = NSMutableAttributedString()
    private var paragraph = NSMutableAttributedString()
    private var headingLevel: Int?
    private var inRun = false
    private var inRunProperties = false
    private var runBold = false
    private var inText = false
    private var text = ""

    var result: NSAttributedString { output }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String] = [:]) {
        switch name {
        case "w:p":
            paragraph = NSMutableAttributedString()
            headingLevel = nil
        case "w:pStyle":
            // Google Docs and Word name heading styles "Heading1"… and "Title".
            let style = (attributes["w:val"] ?? "").lowercased()
            if style == "title" { headingLevel = 0 }
            else if style.hasPrefix("heading"), let level = Int(style.dropFirst("heading".count)) { headingLevel = level }
        case "w:r":
            inRun = true
            runBold = false
        case "w:rPr":
            inRunProperties = inRun
        case "w:b":
            if inRunProperties {
                let value = (attributes["w:val"] ?? "true").lowercased()
                runBold = !["0", "false", "off"].contains(value)
            }
        case "w:t":
            inText = true
            text = ""
        case "w:tab":
            if inRun { append("\t") }
        case "w:br", "w:cr":
            if inRun { append("\n") }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { text += string }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        switch name {
        case "w:t":
            inText = false
            append(text)
        case "w:rPr":
            inRunProperties = false
        case "w:r":
            inRun = false
        case "w:p":
            paragraph.append(NSAttributedString(string: "\n", attributes: attributes(bold: false)))
            output.append(paragraph)
        default:
            break
        }
    }

    private func append(_ s: String) {
        paragraph.append(NSAttributedString(string: s, attributes: attributes(bold: runBold)))
    }

    private static let paragraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = 6
        return style
    }()

    private func attributes(bold: Bool) -> [NSAttributedString.Key: Any] {
        let size: CGFloat
        switch headingLevel {
        case 0: size = 26
        case 1: size = 22
        case 2: size = 19
        case .some: size = 17
        case nil: size = 16
        }
        let isBold = bold || headingLevel != nil
        return [
            .font: isBold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size),
            .paragraphStyle: Self.paragraphStyle,
        ]
    }
}
#endif
