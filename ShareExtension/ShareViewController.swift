import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The sheet shown after choosing Stash in another app's share menu.
///
/// It only records the link and opens the app. Extensions get too little memory and time to
/// download here, and iOS doesn't let them start the app in the background.
final class ShareViewController: UIViewController {
    private let model = ShareModel()
    private var started = false
    private var saving: Task<Bool, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        ShareLog.note("sheet: opened")
        saving = Task { await saveLink() }
        view.backgroundColor = UIColor(named: "Tray")
        let host = UIHostingController(rootView: ShareView(
            model: model, open: { [weak self] in Task { await self?.openApp() } }, cancel: { [weak self] in self?.finish() }))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    /// Saves the link straight away, so it reaches Stash even if this sheet is closed early.
    private func saveLink() async -> Bool {
        guard let link = await findLink() else {
            ShareLog.note("sheet: no link")
            model.state = .noLink
            return false
        }
        do { try Inbox.add(LinkRequest(url: link, kind: .mp4)) } catch {
            ShareLog.note("sheet: couldn't save link: \(error)")
            model.state = .failed
            return false
        }
        ShareLog.note("sheet: link saved")
        return true
    }

    private func findLink() async -> URL? {
        for item in extensionContext?.inputItems as? [NSExtensionItem] ?? [] {
            if let text = item.attributedContentText?.string, let link = LinkFinder.firstLink(in: text) { return link }
            for provider in item.attachments ?? [] {
                for type in [UTType.url, .plainText] where provider.hasItemConformingToTypeIdentifier(type.identifier) {
                    if let text = await Self.text(from: provider, type), let link = LinkFinder.firstLink(in: text) { return link }
                }
            }
        }
        return nil
    }

    /// Gives up after a few seconds, because some apps never answer.
    private static func text(from provider: NSItemProvider, _ type: UTType) async -> String? {
        await withCheckedContinuation { continuation in
            let once = Once(continuation)
            provider.loadItem(forTypeIdentifier: type.identifier) { value, _ in
                once.finish((value as? URL)?.absoluteString ?? (value as? String)
                    ?? (value as? Data).map { String(decoding: $0, as: UTF8.self) })
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 4) { once.finish(nil) }
        }
    }

    /// There is nothing to choose: open Stash straight away.
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        Task {
            guard await saving?.value == true else { return }
            model.state = .added
            await openApp()
        }
    }

    /// Opens Stash, and only then closes this sheet. iOS can refuse while the share menu is still
    /// closing, so it tries a few times, then leaves a button to press.
    private func openApp() async {
        for attempt in 1...4 {
            let opened = await requestOpen()
            ShareLog.note("sheet: open attempt \(attempt): \(opened)")
            if opened {
                try? await Task.sleep(for: .milliseconds(300))
                return finish()
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        model.state = .needsTap
    }

    /// Extensions have no official way to open their app, so find UIApplication up the responder
    /// chain. If this ever stops working, the link still waits in the inbox.
    private func requestOpen() async -> Bool {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication { return await application.open(Inbox.openURL, options: [:]) }
            responder = current.next
        }
        return false
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }
}

/// Lets only the first of two answers through.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String?, Never>?

    init(_ continuation: CheckedContinuation<String?, Never>) { self.continuation = continuation }

    func finish(_ value: String?) {
        let waiting = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(returning: value)
    }
}

@MainActor @Observable
final class ShareModel {
    enum State { case loading, noLink, added, needsTap, failed }
    var state = State.loading
}
