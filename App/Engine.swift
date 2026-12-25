import Foundation

struct EngineProgress: Decodable {
    var id: UUID
    var stage: String
    var title: String?
    var fraction: Double?
    var speed: Double?
    var thumbnail: String?
}

struct EngineResult: Decodable {
    struct File: Decodable {
        var path: String
        var video: Bool
        var audio: Bool
        var url: URL { URL(filePath: path) }
    }

    struct Item: Decodable {
        var title: String
        var author: String
        var site: String
        var duration: Double
        var files: [File]
        var thumbnail: String?
    }

    var ok: Bool
    var items: [Item]?
    var code: String?
    var error: String?
    var log: [String]?
    var version: String?
    var updated: Bool?
}

struct EngineJob: Encodable {
    var id: UUID
    var url: String
    var kind: String
    var max_side: Int
    var workdir: String
    var cachedir: String
    var cookiefile: String?
}

/// Runs yt-dlp in the embedded Python interpreter, one call at a time.
final class Engine: @unchecked Sendable {
    static let shared = Engine()

    struct Paths {
        var home: String?
        var app: String
        var packages: String
        var updates: String

        static var bundled: Paths {
            let bundle = Bundle.main.bundleURL
            return Paths(
                home: bundle.appending(path: "python").path(percentEncoded: false),
                app: bundle.appending(path: "PythonApp").path(percentEncoded: false),
                packages: bundle.appending(path: "PythonApp/app_packages").path(percentEncoded: false),
                updates: URL.applicationSupportDirectory.appending(path: "Engine").path(percentEncoded: false))
        }
    }

    var paths = Paths.bundled
    private let lock = NSLock()
    private var cancelled: Set<UUID> = []
    private var onProgress: ((EngineProgress) -> Void)?
    private let running = NSLock()  // Held for the length of one Python call.
    private var startError: String?
    private var started = false

    func run(_ job: EngineJob, onProgress: @escaping (EngineProgress) -> Void) async -> EngineResult {
        let json = String(decoding: (try? JSONEncoder().encode(job)) ?? Data(), as: UTF8.self)
        let result = await call("run_job", json, onProgress)
        _ = lock.withLock { cancelled.remove(job.id) }
        return result
    }

    func info() async -> EngineResult { await call("engine_info", "{}", nil) }
    func update() async -> EngineResult { await call("update_engine", "{}", nil) }

    func cancel(_ id: UUID) {
        _ = lock.withLock { cancelled.insert(id) }
    }

    /// Called from Python. Returning true stops the current job.
    fileprivate func received(_ json: UnsafePointer<CChar>) -> Bool {
        guard let progress = try? JSONDecoder().decode(EngineProgress.self, from: Data(String(cString: json).utf8))
        else { return false }
        let (handler, stop) = lock.withLock { (onProgress, cancelled.contains(progress.id)) }
        if !stop && progress.stage != "log" { handler?(progress) }
        return stop
    }

    private func call(_ function: String, _ json: String, _ handler: ((EngineProgress) -> Void)?) async -> EngineResult {
        await withCheckedContinuation { continuation in
            // YouTube's solver recurses deeply, so it needs far more than the default 512 KB stack.
            let thread = Thread { [self] in
                let result = running.withLock { () -> EngineResult in
                    startIfNeeded()
                    if let startError {
                        return EngineResult(ok: false, code: "unknown", error: startError)
                    }
                    lock.withLock { onProgress = handler }
                    defer { lock.withLock { onProgress = nil } }
                    guard let raw = stash_python_call(function, json, { text in
                        guard let text else { return 0 }
                        return Engine.shared.received(text) ? 1 : 0
                    }) else { return EngineResult(ok: false, code: "unknown", error: "No reply from the engine") }
                    defer { free(raw) }
                    do {
                        return try JSONDecoder().decode(EngineResult.self, from: Data(String(cString: raw).utf8))
                    } catch {
                        return EngineResult(ok: false, code: "unknown", error: "Unreadable engine reply: \(error)")
                    }
                }
                continuation.resume(returning: result)
            }
            thread.stackSize = 64 << 20
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }

    private func startIfNeeded() {
        guard !started else { return }
        started = true
        try? FileManager.default.createDirectory(atPath: paths.updates, withIntermediateDirectories: true)
        setenv("STASH_BUNDLED_PACKAGES", paths.packages, 1)
        setenv("STASH_UPDATES_DIR", paths.updates, 1)
        var searchPaths = [strdup(paths.app), strdup(paths.packages)].map { UnsafePointer<CChar>($0) }
        if let error = stash_python_start(paths.home, &searchPaths, Int32(searchPaths.count)) {
            startError = String(cString: error)
            free(error)
        }
        searchPaths.forEach { free(UnsafeMutablePointer(mutating: $0)) }
    }
}
