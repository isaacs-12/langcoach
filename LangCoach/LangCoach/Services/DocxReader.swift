import Compression
import Foundation
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// A minimal `.docx` reader: unzips `word/document.xml` and turns its
/// paragraphs/runs into an attributed string, preserving bold and headings
/// (which is what the study-memory distiller keys on).
///
/// macOS has a native Word importer; iOS doesn't, so this is what lets a
/// Google Doc downloaded as .docx be imported on the phone. It intentionally
/// ignores everything it doesn't need (images, styles, footnotes, comments).
enum DocxReader {
    enum DocxError: LocalizedError {
        case notAZip
        case missingDocument
        case corrupt

        var errorDescription: String? {
            switch self {
            case .notAZip: return "The file isn't a valid .docx document."
            case .missingDocument: return "The .docx file has no readable text."
            case .corrupt: return "The .docx file appears to be damaged."
            }
        }
    }

    static func read(_ url: URL) throws -> NSAttributedString {
        let archive = try Data(contentsOf: url)
        let xml = try ZipReader(archive).entry(named: "word/document.xml")
        let builder = DocumentXMLBuilder()
        let parser = XMLParser(data: xml)
        parser.delegate = builder
        guard parser.parse() else { throw DocxError.corrupt }
        guard builder.output.length > 0 else { throw DocxError.missingDocument }
        return builder.output
    }
}

/// Just enough of the ZIP format to pull one named entry out of an archive
/// held in memory (stored or deflated; no ZIP64, no encryption).
struct ZipReader {
    private let data: Data

    init(_ data: Data) { self.data = data }

    func entry(named name: String) throws -> Data {
        guard let eocd = endOfCentralDirectory() else { throw DocxReader.DocxError.notAZip }
        let entryCount = Int(u16(eocd + 10))
        var offset = Int(u32(eocd + 16))
        for _ in 0..<entryCount {
            guard offset + 46 <= data.count, u32(offset) == 0x0201_4b50 else { throw DocxReader.DocxError.corrupt }
            let method = u16(offset + 10)
            let compressedSize = Int(u32(offset + 20))
            let uncompressedSize = Int(u32(offset + 24))
            let nameLength = Int(u16(offset + 28))
            let extraLength = Int(u16(offset + 30))
            let commentLength = Int(u16(offset + 32))
            let localHeader = Int(u32(offset + 42))
            guard offset + 46 + nameLength <= data.count else { throw DocxReader.DocxError.corrupt }
            let entryName = String(decoding: slice(offset + 46, nameLength), as: UTF8.self)
            if entryName == name {
                return try extract(localHeader: localHeader, method: method,
                                   compressedSize: compressedSize, uncompressedSize: uncompressedSize)
            }
            offset += 46 + nameLength + extraLength + commentLength
        }
        throw DocxReader.DocxError.missingDocument
    }

    private func extract(localHeader: Int, method: UInt16, compressedSize: Int, uncompressedSize: Int) throws -> Data {
        guard localHeader + 30 <= data.count, u32(localHeader) == 0x0403_4b50 else { throw DocxReader.DocxError.corrupt }
        let start = localHeader + 30 + Int(u16(localHeader + 26)) + Int(u16(localHeader + 28))
        guard start + compressedSize <= data.count else { throw DocxReader.DocxError.corrupt }
        let payload = slice(start, compressedSize)
        switch method {
        case 0:
            return Data(payload)
        case 8:
            // Guard against a lying header before allocating (zip-bomb hygiene).
            guard uncompressedSize > 0, uncompressedSize <= 200 * 1024 * 1024 else { throw DocxReader.DocxError.corrupt }
            var output = Data(count: uncompressedSize)
            let written = output.withUnsafeMutableBytes { destination -> Int in
                payload.withUnsafeBytes { source -> Int in
                    guard let dst = destination.bindMemory(to: UInt8.self).baseAddress,
                          let src = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    // COMPRESSION_ZLIB is raw DEFLATE, which is what ZIP stores.
                    return compression_decode_buffer(dst, uncompressedSize, src, compressedSize, nil, COMPRESSION_ZLIB)
                }
            }
            guard written == uncompressedSize else { throw DocxReader.DocxError.corrupt }
            return output
        default:
            throw DocxReader.DocxError.corrupt
        }
    }

    /// The End Of Central Directory record sits at the very end, after an
    /// optional comment of up to 64 KB — scan backwards for its signature.
    private func endOfCentralDirectory() -> Int? {
        guard data.count >= 22 else { return nil }
        let lowest = max(0, data.count - 22 - 65_535)
        var index = data.count - 22
        while index >= lowest {
            if u32(index) == 0x0605_4b50 { return index }
            index -= 1
        }
        return nil
    }

    private func slice(_ offset: Int, _ length: Int) -> Data {
        data.subdata(in: (data.startIndex + offset)..<(data.startIndex + offset + length))
    }

    private func u16(_ offset: Int) -> UInt16 {
        let i = data.startIndex + offset
        return UInt16(data[i]) | (UInt16(data[i + 1]) << 8)
    }

    private func u32(_ offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return UInt32(data[i]) | (UInt32(data[i + 1]) << 8) | (UInt32(data[i + 2]) << 16) | (UInt32(data[i + 3]) << 24)
    }
}

/// Walks WordprocessingML: `w:p` paragraphs containing `w:r` runs, whose
/// `w:rPr` may carry `w:b` (bold) and whose `w:t` holds the text.
private final class DocumentXMLBuilder: NSObject, XMLParserDelegate {
    let output = NSMutableAttributedString()

    private var inText = false
    private var inRunProperties = false
    private var runIsBold = false
    private var paragraphIsHeading = false
    private var buffer = ""

    private static let bodySize: CGFloat = 15

    private func font(bold: Bool, heading: Bool) -> PlatformFont {
        let size = heading ? Self.bodySize + 5 : Self.bodySize
        return (bold || heading) ? PlatformFont.boldSystemFont(ofSize: size) : PlatformFont.systemFont(ofSize: size)
    }

    private func append(_ text: String) {
        guard !text.isEmpty else { return }
        output.append(NSAttributedString(
            string: text,
            attributes: [.font: font(bold: runIsBold, heading: paragraphIsHeading)]
        ))
    }

    private static func isOn(_ attributes: [String: String]) -> Bool {
        let value = attributes["w:val"]?.lowercased()
        return value != "0" && value != "false" && value != "none"
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        switch elementName {
        case "w:p":
            paragraphIsHeading = false
        case "w:pStyle":
            let style = attributeDict["w:val"]?.lowercased() ?? ""
            paragraphIsHeading = style.hasPrefix("heading") || style == "title"
        case "w:r":
            runIsBold = false
        case "w:rPr":
            inRunProperties = true
        case "w:b":
            if inRunProperties { runIsBold = Self.isOn(attributeDict) }
        case "w:t":
            inText = true
            buffer = ""
        case "w:tab":
            append("\t")
        case "w:br", "w:cr":
            append("\n")
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { buffer += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch elementName {
        case "w:t":
            inText = false
            append(buffer)
            buffer = ""
        case "w:rPr":
            inRunProperties = false
        case "w:tc":
            append("\t")
        case "w:p":
            append("\n")
            paragraphIsHeading = false
        default:
            break
        }
    }
}
