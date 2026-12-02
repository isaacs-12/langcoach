#if os(iOS)
import Foundation
import Compression
import UIKit

/// Reads Word (.docx) files on iPhone, where `NSAttributedString` has no Office
/// importer. A .docx is a ZIP archive; this pulls `word/document.xml` out of it
/// and keeps paragraphs, bold runs (bold = "remember this" for the distiller)
/// and headings. The Mac uses AppKit's richer importer instead.
enum DocxReader {
    enum ReadError: Error { case notADocx, unsupportedCompression }

    static func read(_ data: Data) throws -> NSAttributedString {
        let xml = try ZipArchive(data).extract("word/document.xml")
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

// MARK: - Minimal ZIP reader

/// Just enough of the ZIP format to read one member: the central directory,
/// stored (0) and deflated (8) entries. No ZIP64 — documents are far below 4 GB.
private struct ZipArchive {
    let data: Data

    init(_ data: Data) { self.data = data }

    func extract(_ path: String) throws -> Data {
        let bytes = [UInt8](data)
        guard let eocd = endOfCentralDirectory(bytes) else { throw DocxReader.ReadError.notADocx }
        let count = Int(u16(bytes, eocd + 10))
        var offset = Int(u32(bytes, eocd + 16))

        for _ in 0..<count {
            guard offset + 46 <= bytes.count, u32(bytes, offset) == 0x0201_4b50 else { break }
            let method = u16(bytes, offset + 10)
            let compressedSize = Int(u32(bytes, offset + 20))
            let size = Int(u32(bytes, offset + 24))
            let nameLength = Int(u16(bytes, offset + 28))
            let extraLength = Int(u16(bytes, offset + 30))
            let commentLength = Int(u16(bytes, offset + 32))
            let localHeader = Int(u32(bytes, offset + 42))
            guard offset + 46 + nameLength <= bytes.count else { break }
            let name = String(decoding: bytes[(offset + 46)..<(offset + 46 + nameLength)], as: UTF8.self)
            offset += 46 + nameLength + extraLength + commentLength
            guard name == path else { continue }

            // The local header repeats the name and has its own extra field.
            guard localHeader + 30 <= bytes.count, u32(bytes, localHeader) == 0x0403_4b50 else {
                throw DocxReader.ReadError.notADocx
            }
            let start = localHeader + 30 + Int(u16(bytes, localHeader + 26)) + Int(u16(bytes, localHeader + 28))
            guard start + compressedSize <= bytes.count else { throw DocxReader.ReadError.notADocx }
            let payload = Array(bytes[start..<(start + compressedSize)])
            switch method {
            case 0: return Data(payload)
            case 8: return try inflate(payload, size: size)
            default: throw DocxReader.ReadError.unsupportedCompression
            }
        }
        throw DocxReader.ReadError.notADocx
    }

    private func endOfCentralDirectory(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= 22 else { return nil }
        // The record sits at the end, followed by an optional comment (≤ 64 KB).
        let lowest = max(0, bytes.count - 22 - 65_535)
        var i = bytes.count - 22
        while i >= lowest {
            if u32(bytes, i) == 0x0605_4b50 { return i }
            i -= 1
        }
        return nil
    }

    /// Raw DEFLATE (RFC 1951), which is what `COMPRESSION_ZLIB` decodes.
    private func inflate(_ input: [UInt8], size: Int) throws -> Data {
        guard size > 0 else { return Data() }
        var output = [UInt8](repeating: 0, count: size)
        let written = compression_decode_buffer(&output, size, input, input.count, nil, COMPRESSION_ZLIB)
        guard written == size else { throw DocxReader.ReadError.notADocx }
        return Data(output)
    }

    private func u16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
    private func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }
}
#endif
