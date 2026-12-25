import SwiftUI

@MainActor
final class AppModel {
    let library: Library
    let queue: DownloadQueue

    init() {
        Self.roundNavigationTitles()
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        library = Library()
        queue = DownloadQueue(library: library)
    }

    /// SwiftUI's rounded font setting doesn't reach navigation titles.
    private static func roundNavigationTitles() {
        func rounded(_ style: UIFont.TextStyle, _ weight: UIFont.Weight) -> UIFont {
            let size = UIFont.preferredFont(forTextStyle: style).pointSize
            let base = UIFont.systemFont(ofSize: size, weight: weight)
            return base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? base
        }
        UINavigationBar.appearance().largeTitleTextAttributes = [.font: rounded(.largeTitle, .bold)]
        UINavigationBar.appearance().titleTextAttributes = [.font: rounded(.headline, .semibold)]
    }
}

@main
struct StashApp: App {
    @Environment(\.scenePhase) private var phase
    static let model = AppModel()

    /// A shortcut can start the app without a window, so the model can't wait for one.
    init() { _ = Self.model }

    var body: some Scene {
        WindowGroup {
            let model = Self.model
            HomeView()
                .environment(model.library)
                .environment(model.queue)
                .onOpenURL { _ in
                    ShareLog.note("app: opened by the share sheet")
                    model.queue.collectShared()
                }
                .task(id: phase) {
                    // A link can arrive just after Stash comes to the front.
                    guard phase == .active else { return }
                    ShareLog.note("app: in front")
                    while !Task.isCancelled {
                        model.queue.collectShared()
                        ShareLog.copy(to: .applicationSupportDirectory.appending(path: "share-log.txt"))
                        try? await Task.sleep(for: .seconds(1))
                    }
                }
                .onChange(of: phase, initial: true) {
                    if phase == .inactive { model.queue.leavingApp() }
                    guard phase == .active else { return }
                    model.queue.collectShared()
                    Task {
                        await PhotoSaver.askIfNeeded()
                        await model.library.saveToGallery()
                    }
                }
        }
    }
}
