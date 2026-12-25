import AVFoundation
import Foundation

struct DownloadFailure: LocalizedError {
    var code: String
    var detail: String?

    var errorDescription: String? {
        switch code {
        case "unsupported": "Only YouTube, Instagram and TikTok links work here."
        case "blocked": "The site is limiting downloads from this connection. Wait a while, or switch between Wi‑Fi and mobile data."
        case "age": "This video is age-restricted, so it can’t be downloaded."
        case "login": "This post needs an account to view. For Instagram, sign in from Settings and try again."
        case "private": "This post is private."
        case "drm": "This video is copy-protected and can’t be downloaded."
        case "region": "This video isn’t available in your region."
        case "live": "Live streams can’t be downloaded until they end."
        case "gone": "This post was removed or isn’t available."
        case "format": "There’s no video or sound to download in this post."
        case "silent": "This video has no sound, so there’s no MP3 to make. Try MP4 instead."
        case "network": "The connection dropped. Check your internet and try again."
        case "interrupted": "This was interrupted before it finished."
        default: "This download failed. Updating the engine in Settings often fixes it."
        }
    }
}

struct FinishedMedia {
    var file: URL
    var title: String
    var author: String
    var site: String
    var kind: MediaKind
    var duration: Double
    var artwork: Data?
}

enum DownloadStage: String {
    case preparing = "Looking up link", downloading = "Downloading"
    case merging = "Combining video and sound", converting = "Converting to MP3"
}

struct JobProgress: Equatable {
    var stage: DownloadStage = .preparing
    var fraction: Double?
    var title: String?
    var bytesPerSecond: Double?
    var thumbnail: URL?
}

/// Turns one link into finished MP4 or MP3 files in `workdir`.
enum Processor {
    typealias Update = (JobProgress) -> Void

    static func process(
        _ request: LinkRequest, maxSide: Int, workdir: URL, cookieFile: URL?,
        isCancelled: @escaping () -> Bool, update: @escaping Update
    ) async throws -> [FinishedMedia] {
        let caches = URL.cachesDirectory.appending(path: "yt-dlp").path(percentEncoded: false)
        let job = EngineJob(
            id: request.id, url: request.url.absoluteString, kind: request.kind.rawValue, max_side: maxSide,
            workdir: workdir.path(percentEncoded: false), cachedir: caches,
            cookiefile: Site(url: request.url) == .instagram ? cookieFile?.path(percentEncoded: false) : nil)
        update(JobProgress())
        let result = await Engine.shared.run(job) { progress in
            guard progress.stage == "downloading" else { return }
            update(JobProgress(
                stage: .downloading, fraction: progress.fraction, title: progress.title,
                bytesPerSecond: progress.speed, thumbnail: progress.thumbnail.flatMap(URL.init(string:))))
        }
        if result.code == "cancelled" || isCancelled() { throw CancellationError() }
        guard result.ok, let items = result.items else {
            let log = (result.log ?? []).joined(separator: "\n")
            throw DownloadFailure(code: result.code ?? "unknown", detail: [result.error, log].compactMap { $0 }.joined(separator: "\n\n"))
        }

        var finished: [FinishedMedia] = []
        for (index, item) in items.enumerated() {
            let artwork = item.thumbnail.flatMap { MediaTools.jpegArtwork(from: URL(filePath: $0)) }
            let output = workdir.appending(path: "final-\(index).\(request.kind.rawValue)")
            switch request.kind {
            case .mp3:
                guard let source = item.files.first(where: \.audio) else { throw DownloadFailure(code: "silent") }
                update(JobProgress(stage: .converting, fraction: 0, title: item.title))
                try await MediaTools.makeMP3(
                    from: source.url, to: output, title: item.title, artist: item.author, artwork: artwork, duration: item.duration,
                    progress: { update(JobProgress(stage: .converting, fraction: $0, title: item.title)) }, isCancelled: isCancelled)
            case .mp4:
                guard let video = item.files.first(where: \.video) else { throw DownloadFailure(code: "format") }
                if !video.audio, let audio = item.files.first(where: { $0.audio && !$0.video }) {
                    update(JobProgress(stage: .merging, title: item.title))
                    try await MediaTools.merge(video: video.url, audio: audio.url, to: output)
                } else {
                    try? FileManager.default.removeItem(at: output)
                    try FileManager.default.moveItem(at: video.url, to: output)
                }
            }
            if isCancelled() { throw CancellationError() }
            let duration = item.duration > 0 ? item.duration : (try? await AVURLAsset(url: output).load(.duration).seconds) ?? 0
            finished.append(FinishedMedia(
                file: output, title: item.title, author: item.author, site: item.site,
                kind: request.kind, duration: duration, artwork: artwork))
        }
        return finished
    }
}
