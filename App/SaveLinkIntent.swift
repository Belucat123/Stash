import AppIntents
import Foundation

enum SaveFormat: String, AppEnum {
    case video, audio

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Format"
    static let caseDisplayRepresentations: [SaveFormat: DisplayRepresentation] = [.video: "MP4 video", .audio: "MP3 audio"]
    var kind: MediaKind { self == .video ? .mp4 : .mp3 }
}

/// Shown by the shortcut when a video didn't end up where it should.
struct SaveProblem: Error, CustomLocalizedStringResourceConvertible {
    var message: String
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

/// Downloads the link that a shortcut in the share menu passes on, without opening Stash.
@available(iOS 27.0, *)
struct SaveLinkIntent: LongRunningIntent {
    static let title: LocalizedStringResource = "Save to Stash"
    static let description = IntentDescription("Downloads a YouTube, Instagram or TikTok link.")
    static let supportedModes: IntentModes = .background
    /// Only the app can download.
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Parameter(title: "Format", default: .video) var format: SaveFormat
    @Parameter(title: "Link") var link: String?

    static var parameterSummary: some ParameterSummary { Summary("Save \(\.$link) as \(\.$format)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let url = link.flatMap(LinkFinder.firstLink(in:)) else {
            // An empty Link means the shortcut isn't passing on what was shared.
            throw SaveProblem(message: (link ?? "").isEmpty
                ? "No video link. In the shortcut, tap Link, then Select Variable, then Shortcut Input."
                : "No video link. Share a video from YouTube, Instagram or TikTok.")
        }
        let queue = StashApp.model.queue
        let job = queue.addShared(url, as: format.kind)
        // Most clips finish inside the 30 seconds every shortcut gets. Asking for more makes iOS
        // show a progress display of its own, so only do that when it's needed.
        if await !queue.follow(job, for: .seconds(15), progress: nil) {
            let progress = progress
            _ = try? await performBackgroundTask { await queue.follow(job, for: nil, progress: progress) }
            _ = await queue.follow(job, for: nil, progress: nil)
        }
        if let problem = queue.problem(with: job) { throw SaveProblem(message: problem) }
        return .result()
    }
}
