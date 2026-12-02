import Foundation

/// Constants for notes that originate in Google Drive.
enum DriveSource {
    /// `StudyDocument.sourcePath` / `NoteFolder.sourcePath` prefix for Drive items.
    static let pathPrefix = "gdrive:"

    static func path(for id: String) -> String { pathPrefix + id }
}

/// A file or folder in Google Drive.
struct DriveItem: Identifiable, Hashable, Decodable {
    var id: String
    var name: String
    var mimeType: String
    var modifiedTime: Date?
    var createdTime: Date?

    static let folderType = "application/vnd.google-apps.folder"
    static let googleDocType = "application/vnd.google-apps.document"

    var isFolder: Bool { mimeType == Self.folderType }
    var isGoogleDoc: Bool { mimeType == Self.googleDocType }

    /// File extension to treat a (non-Google-Docs) Drive file as, when importable.
    var importableExtension: String? {
        let fromName = (name as NSString).pathExtension.lowercased()
        if DocumentImporter.allowedExtensions.contains(fromName), fromName != "gdoc" { return fromName }
        switch mimeType {
        case "application/pdf": return "pdf"
        case "text/plain": return "txt"
        case "text/markdown": return "md"
        case "text/html": return "html"
        case "application/rtf", "text/rtf": return "rtf"
        case "application/vnd.openxmlformats-officedocument.wordprocessingml.document": return "docx"
        default: return nil
        }
    }

    var isImportable: Bool { isGoogleDoc || importableExtension != nil }
}

enum DriveError: LocalizedError {
    case http(Int, String)
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .http(let code, let message):
            if code == 403 || code == 404 {
                return "Google Drive wouldn't share that item (\(code)). \(message)"
            }
            return "Google Drive error \(code). \(message)"
        case .unreadable(let name):
            return "Couldn't read “\(name)” from Google Drive."
        }
    }
}

/// A thin client for the handful of Drive v3 calls the app needs. Talking to
/// the Drive API directly (rather than reading `.gdoc` stubs out of a mounted
/// "Google Drive for desktop" folder) is what makes Drive sync work the same
/// on iPhone and Mac.
struct DriveClient {
    let token: String

    /// Roots the folder browser starts from.
    enum Root: String, CaseIterable, Identifiable {
        case myDrive, sharedWithMe
        var id: String { rawValue }
        var title: String { self == .myDrive ? "My Drive" : "Shared with me" }
    }

    func children(of root: Root) async throws -> [DriveItem] {
        switch root {
        case .myDrive: return try await list(query: "'root' in parents and trashed = false")
        case .sharedWithMe: return try await list(query: "sharedWithMe = true and trashed = false")
        }
    }

    func children(ofFolder id: String) async throws -> [DriveItem] {
        // Folder ids are opaque tokens from the API, but escape anyway.
        let safe = id.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        return try await list(query: "'\(safe)' in parents and trashed = false")
    }

    private func list(query: String) async throws -> [DriveItem] {
        struct Page: Decodable {
            var files: [DriveItem]
            var nextPageToken: String?
        }
        var items: [DriveItem] = []
        var pageToken: String?
        repeat {
            var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            components.queryItems = [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "fields", value: "nextPageToken,files(id,name,mimeType,modifiedTime,createdTime)"),
                URLQueryItem(name: "pageSize", value: "200"),
                URLQueryItem(name: "orderBy", value: "folder,name"),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
                URLQueryItem(name: "includeItemsFromAllDrives", value: "true"),
            ]
            if let pageToken { components.queryItems?.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            let data = try await get(components.url!)
            let page = try Self.decoder.decode(Page.self, from: data)
            items += page.files
            pageToken = page.nextPageToken
        } while pageToken != nil
        return items
    }

    /// A Google Doc exported as HTML (keeps bold/headings for the reader and distiller).
    func exportHTML(fileID: String) async throws -> Data {
        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files/\(fileID)/export")!
        components.queryItems = [URLQueryItem(name: "mimeType", value: "text/html")]
        return try await get(components.url!)
    }

    /// The raw bytes of a regular (non-Google-Docs) file.
    func download(fileID: String) async throws -> Data {
        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files/\(fileID)")!
        components.queryItems = [
            URLQueryItem(name: "alt", value: "media"),
            URLQueryItem(name: "supportsAllDrives", value: "true"),
        ]
        return try await get(components.url!)
    }

    private func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw DriveError.http(http.statusCode, Self.apiMessage(from: data) ?? "")
        }
        return data
    }

    /// Pulls Google's `error.message` out of a Drive API JSON error body.
    static func apiMessage(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = json["error"] as? [String: Any],
              let message = error["message"] as? String else { return nil }
        return message
    }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        // Drive timestamps are RFC 3339 with fractional seconds.
        decoder.dateDecodingStrategy = .custom { decoder in
            let raw = try decoder.singleValueContainer().decode(String.self)
            let withFraction = ISO8601DateFormatter()
            withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = withFraction.date(from: raw) ?? ISO8601DateFormatter().date(from: raw) {
                return date
            }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad date \(raw)"))
        }
        return decoder
    }()
}
