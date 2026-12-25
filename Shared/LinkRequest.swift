import Foundation

enum MediaKind: String, Codable, CaseIterable, Identifiable {
    case mp4, mp3

    var id: String { rawValue }
    var label: String { rawValue.uppercased() }
    var detail: String { self == .mp4 ? "Video" : "Audio only" }
    var symbol: String { self == .mp4 ? "film" : "music.note" }
}

/// One link the user asked to download.
struct LinkRequest: Codable, Identifiable, Equatable {
    var id = UUID()
    var url: URL
    var kind: MediaKind
    var date = Date()
    /// From the link preview, if it loaded in time. Lets the download show a title at once.
    var title: String?
    var thumbnail: URL?
}

enum Site: String, Codable {
    case youtube = "YouTube", instagram = "Instagram", tiktok = "TikTok"

    private var domains: [String] {
        switch self {
        case .youtube: ["youtube.com", "youtu.be", "youtube-nocookie.com"]
        case .instagram: ["instagram.com"]
        case .tiktok: ["tiktok.com"]
        }
    }

    init?(url: URL) {
        guard ["http", "https"].contains(url.scheme?.lowercased()), let host = url.host()?.lowercased() else { return nil }
        let match = [Site.youtube, .instagram, .tiktok].first { site in
            site.domains.contains { host == $0 || host.hasSuffix("." + $0) }
        }
        guard let match else { return nil }
        self = match
    }
}

enum LinkFinder {
    /// The first supported link in some text. Apps often share a caption with the link inside it.
    static func firstLink(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for match in detector.matches(in: text, range: range) {
            guard var url = match.url else { continue }
            if url.scheme?.lowercased() == "http",
               var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                parts.scheme = "https"  // The detector assumes http for links typed without a scheme.
                url = parts.url ?? url
            }
            if Site(url: url) != nil { return url }
        }
        return nil
    }
}

/// Hands links from the share extension to the app, as one small file per link in the App Group.
enum Inbox {
    static let openURL = URL(string: "stashdownloader://inbox")!

    fileprivate static var container: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }

    private static var folder: URL? {
        guard let container else { return nil }
        let folder = container.appending(path: "Inbox", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func add(_ request: LinkRequest) throws {
        guard let folder else { throw CocoaError(.fileNoSuchFile) }
        try JSONEncoder().encode(request).write(to: folder.appending(path: "\(request.id).json"), options: .atomic)
    }

    static func takeAll() -> [LinkRequest] {
        guard let folder,
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        else { return [] }
        return files.filter { $0.pathExtension == "json" }.compactMap { file in
            defer { try? FileManager.default.removeItem(at: file) }
            guard let data = try? Data(contentsOf: file) else { return nil }
            return try? JSONDecoder().decode(LinkRequest.self, from: data)
        }.sorted { $0.date < $1.date }
    }
}

/// The last steps of recent shares, to find out where one got lost. Holds no links or titles.
enum ShareLog {
    static func note(_ step: String) {
        guard let file = Inbox.container?.appending(path: "share-log.txt") else { return }
        let old = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        let lines = old.split(separator: "\n").suffix(99).map(String.init) + ["\(Date.now.formatted(.iso8601.time(includingFractionalSeconds: true))) \(step)"]
        try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    /// Xcode's tools can read the app's own folder but not the shared one.
    static func copy(to file: URL) {
        guard let log = Inbox.container?.appending(path: "share-log.txt"), let data = try? Data(contentsOf: log) else { return }
        try? data.write(to: file, options: .atomic)
    }
}
