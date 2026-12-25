import Foundation
import Observation
import Photos
import UIKit

/// The latest finished download: one file, or several from a post with more than one video.
struct SavedMedia: Codable, Identifiable {
    var id = UUID()
    var title: String
    var kind: MediaKind
    var fileNames: [String]
    var artwork: Data?
    var inGallery = false
    var date = Date()
    /// Where it came from, for the button that goes back there.
    var source: Site?
    /// Set once the user has gone back, so Stash opens empty next time.
    var isDone: Bool?

    var files: [URL] { fileNames.map { Library.folder.appending(path: $0) } }
}

/// Holds the latest download so it can be shared. Videos themselves go to the gallery, which
/// iOS doesn't let Stash read back.
@MainActor @Observable
final class Library {
    private(set) var latest: SavedMedia?
    /// Opens the share menu for this download.
    var sharing: SavedMedia?

    nonisolated static let folder = URL.applicationSupportDirectory.appending(path: "Share", directoryHint: .isDirectory)
    private let index = URL.applicationSupportDirectory.appending(path: "latest.json")

    init() {
        if let data = try? Data(contentsOf: index) { latest = try? JSONDecoder().decode(SavedMedia.self, from: data) }
        if let latest, latest.date.timeIntervalSinceNow < -3600 { clear() }
    }

    /// Takes in a finished download in place of the one before, and saves videos to the gallery.
    func add(_ media: [FinishedMedia], from source: Site?) async throws -> SavedMedia {
        clear()
        guard let first = media.first else { throw DownloadFailure(code: "format") }
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        var item = SavedMedia(title: first.title, kind: first.kind, fileNames: [], artwork: first.artwork, source: source)
        for part in media {
            let name = Self.freeName(for: part.title, extension: part.kind.rawValue, in: Self.folder)
            try FileManager.default.moveItem(at: part.file, to: Self.folder.appending(path: name))
            item.fileNames.append(name)
        }
        latest = item
        save()
        await saveToGallery()
        return latest ?? item
    }

    /// Does nothing if it's there already, or if Photos isn't allowed.
    func saveToGallery() async {
        guard let item = latest, item.kind == .mp4, !item.inGallery else { return }
        do { try await PhotoSaver.save(item.files) } catch { return }
        guard latest?.id == item.id else { return }
        latest?.inGallery = true
        save()
    }

    /// Takes it off the screen. The file stays until the next download, in case it's still being sent.
    func finishWithLatest() {
        sharing = nil
        latest?.isDone = true
        save()
    }

    private func clear() {
        sharing = nil
        if let latest, !latest.inGallery {
            // This is the only copy, so move it to the Files app instead of deleting it.
            for (file, name) in zip(latest.files, latest.fileNames) {
                let parts = name as NSString
                let free = Self.freeName(for: parts.deletingPathExtension, extension: parts.pathExtension, in: .documentsDirectory)
                try? FileManager.default.moveItem(at: file, to: .documentsDirectory.appending(path: free))
            }
        }
        latest = nil
        try? FileManager.default.removeItem(at: Self.folder)
        try? FileManager.default.removeItem(at: index)
    }

    private func save() {
        try? JSONEncoder().encode(latest).write(to: index, options: .atomic)
    }

    private static func freeName(for title: String, extension ext: String, in folder: URL) -> String {
        let banned = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters).union(.newlines)
        var base = title.components(separatedBy: banned).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        while base.utf8.count > 180 { base.removeLast() }  // The file system allows 255 bytes.
        if base.isEmpty { base = "Untitled" }
        var name = "\(base).\(ext)", number = 2
        while FileManager.default.fileExists(atPath: folder.appending(path: name).path(percentEncoded: false)) {
            name = "\(base) \(number).\(ext)"
            number += 1
        }
        return name
    }
}

enum PhotoSaver {
    struct Denied: Error {}

    /// Asks once, when Stash is opened, so downloads can save later without opening it.
    static func askIfNeeded() async {
        guard PHPhotoLibrary.authorizationStatus(for: .addOnly) == .notDetermined else { return }
        _ = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
    }

    static func save(_ videos: [URL]) async throws {
        // iOS can only ask while Stash is on screen.
        if PHPhotoLibrary.authorizationStatus(for: .addOnly) == .notDetermined {
            guard await UIApplication.shared.applicationState == .active else { throw Denied() }
        }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw Denied() }
        try await PHPhotoLibrary.shared().performChanges {
            // Some files carry the upload's date, which would bury them among old photos.
            for video in videos {
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: video)?.creationDate = Date()
            }
        }
    }
}
