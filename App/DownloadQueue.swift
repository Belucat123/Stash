import Foundation
import Observation

enum Preference {
    static let quality = "maxQuality"
    static let audioOnly = "audioOnly"
}

struct Job: Identifiable {
    enum Status: Equatable {
        case waiting
        case running(JobProgress)
        case failed(message: String, detail: String?)
    }

    var request: LinkRequest
    var title: String?
    var thumbnail: URL?
    var status: Status = .waiting
    var id: UUID { request.id }
    var isFailed: Bool { if case .failed = status { true } else { false } }
}

/// Downloads links one at a time, in the order they were shared.
@MainActor @Observable
final class DownloadQueue {
    private(set) var jobs: [Job] = []
    /// Downloads from the shortcut, which runs without opening Stash or the share menu.
    @ObservationIgnored private var quiet: Set<UUID> = []
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let background = BackgroundRunner()
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private let cancellations = CancellationList()
    @ObservationIgnored private let saved = URL.applicationSupportDirectory.appending(path: "queue.json")

    init(library: Library) {
        self.library = library
        try? FileManager.default.removeItem(at: Self.workFolder)
        restore()
    }

    private static let workFolder = URL.temporaryDirectory.appending(path: "Downloads", directoryHint: .isDirectory)

    // MARK: Adding and removing

    /// Adds a link from the shortcut and returns the download's id. One already downloading keeps its id.
    func addShared(_ url: URL, as kind: MediaKind) -> UUID {
        if let running = jobs.first(where: { !$0.isFailed && $0.request.url == url && $0.request.kind == kind }) { return running.id }
        let request = LinkRequest(url: url, kind: kind)
        quiet.insert(request.id)
        enqueue([request])
        return request.id
    }

    func leavingApp() { background.leavingApp() }

    /// Waits for a download. Returns false if it's still going when `limit` runs out.
    func follow(_ job: UUID, for limit: Duration?, progress: Progress?) async -> Bool {
        let deadline = limit.map { ContinuousClock.now + $0 }
        progress?.totalUnitCount = 1000
        while let current = jobs.first(where: { $0.id == job }), !current.isFailed {
            if let deadline, ContinuousClock.now > deadline { return false }
            if let progress, case .running(let now) = current.status {
                progress.localizedDescription = current.title ?? "Downloading"
                progress.localizedAdditionalDescription = now.stage.rawValue
                if let fraction = now.fraction { progress.completedUnitCount = Int64(fraction * 1000) }
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        progress?.completedUnitCount = 1000
        return true
    }

    /// What to tell someone whose finished download isn't where they expect it.
    func problem(with job: UUID) -> String? {
        if case .failed(let message, _)? = jobs.first(where: { $0.id == job })?.status { return message }
        guard let item = library.latest, item.kind == .mp4, !item.inGallery else { return nil }
        return "Stash can’t add to your gallery yet. Open Stash and allow Photos."
    }

    /// Picks up links saved by the share extension.
    func collectShared() {
        var requests = Inbox.takeAll()
        guard !requests.isEmpty else { return }
        ShareLog.note("app: took \(requests.count) link(s)")
        if UserDefaults.standard.bool(forKey: Preference.audioOnly) {
            for index in requests.indices { requests[index].kind = .mp3 }
        }
        library.sharing = nil
        enqueue(requests)
    }

    private func enqueue(_ requests: [LinkRequest]) {
        let active = jobs.filter { !$0.isFailed }.map(\.request)
        let new = requests.filter { request in
            !active.contains { $0.url == request.url && $0.kind == request.kind }
        }
        guard !new.isEmpty else { return }
        jobs.removeAll(where: \.isFailed)  // Old news once something else is on its way.
        jobs += new.map { Job(request: $0, title: $0.title, thumbnail: $0.thumbnail) }
        persist()
        start()
    }

    func retry(_ job: Job) {
        guard let index = jobs.firstIndex(where: { $0.id == job.id }), jobs[index].isFailed else { return }
        jobs.remove(at: index)
        // A new id, so an earlier cancellation can't apply to this attempt.
        enqueue([LinkRequest(url: job.request.url, kind: job.request.kind, title: job.title, thumbnail: job.thumbnail)])
    }

    /// Cancels a waiting or running download, or clears a failed one.
    func remove(_ job: Job) {
        cancellations.insert(job.id)
        if case .running = job.status { Engine.shared.cancel(job.id) }
        jobs.removeAll { $0.id == job.id }
        persist()
    }

    // MARK: Working through the queue

    private func start() {
        guard worker == nil, jobs.contains(where: { $0.status == .waiting }) else { return }
        background.begin { [weak self] in self?.interruptCurrent() }
        worker = Task {
            while let job = jobs.first(where: { $0.status == .waiting }) {
                await run(job)
            }
            worker = nil
            background.end()
            start()  // A link may have arrived while the background task was closing.
        }
    }

    private func run(_ job: Job) async {
        let id = job.id, cancellations = cancellations
        let folder = Self.workFolder.appending(path: id.uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        change(id) { $0.status = .running(JobProgress()) }
        persist()
        let quality = UserDefaults.standard.integer(forKey: Preference.quality)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let finished = try await Processor.process(
                job.request, maxSide: quality == 0 ? 1080 : quality, workdir: folder,
                cookieFile: InstagramAccount.isSignedIn ? InstagramAccount.cookieFile : nil,
                isCancelled: { cancellations.contains(id) }
            ) { [weak self] progress in
                Task { @MainActor in self?.report(id, progress) }
            }
            let item = try await library.add(finished, from: Site(url: job.request.url))
            if !quiet.contains(id) { library.sharing = item }
            jobs.removeAll { $0.id == id }
        } catch is CancellationError {
            // Removed by the user: the row is already gone. Interrupted: it is already marked.
        } catch let failure as DownloadFailure {
            fail(id, failure.localizedDescription, failure.detail)
        } catch {
            fail(id, error.localizedDescription, String(describing: error))
        }
        persist()
    }

    private func report(_ id: UUID, _ progress: JobProgress) {
        change(id) { job in
            guard case .running = job.status else { return }
            job.status = .running(progress)
            if let title = progress.title { job.title = title }
            if let thumbnail = progress.thumbnail { job.thumbnail = thumbnail }
        }
        if let job = jobs.first(where: { $0.id == id }) {
            background.update(title: job.title ?? "Downloading", stage: progress.stage, fraction: progress.fraction)
        }
    }

    /// iOS ended our background time, or the user stopped the download from iOS's progress display.
    private func interruptCurrent() {
        for job in jobs where !job.isFailed {
            if case .running = job.status { Engine.shared.cancel(job.id) }
            cancellations.insert(job.id)
            fail(job.id, DownloadFailure(code: "interrupted").localizedDescription, nil)
        }
        persist()
    }

    private func fail(_ id: UUID, _ message: String, _ detail: String?) {
        change(id) { $0.status = .failed(message: message, detail: detail) }
    }

    private func change(_ id: UUID, _ edit: (inout Job) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        edit(&jobs[index])
    }

    // MARK: Surviving relaunch

    private struct SavedJob: Codable {
        var request: LinkRequest
        var wasRunning: Bool
    }

    private func persist() {
        let list = jobs.filter { !$0.isFailed }.map { SavedJob(request: $0.request, wasRunning: $0.status != .waiting) }
        try? JSONEncoder().encode(list).write(to: saved, options: .atomic)
    }

    private func restore() {
        guard let data = try? Data(contentsOf: saved),
              let list = try? JSONDecoder().decode([SavedJob].self, from: data) else { return }
        jobs = list.map { entry in
            // Don't restart the running one by itself: if it crashed the app, that would loop.
            Job(request: entry.request, title: entry.request.title, thumbnail: entry.request.thumbnail, status: entry.wasRunning
                ? .failed(message: DownloadFailure(code: "interrupted").localizedDescription, detail: nil) : .waiting)
        }
        persist()
        start()
    }
}

/// Cancelled job ids, readable from the encoder's background thread.
final class CancellationList: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: Set<UUID> = []

    func insert(_ id: UUID) { lock.withLock { _ = ids.insert(id) } }
    func contains(_ id: UUID) -> Bool { lock.withLock { ids.contains(id) } }
}
