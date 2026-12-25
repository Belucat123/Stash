import SwiftUI
import WebKit

/// Optional Instagram sign-in, for posts Instagram only shows to signed-in people.
/// The session cookies stay on this device and are only used for Instagram links.
enum InstagramAccount {
    static let cookieFile = URL.applicationSupportDirectory.appending(path: "instagram-cookies.txt")
    static var isSignedIn: Bool { FileManager.default.fileExists(atPath: cookieFile.path(percentEncoded: false)) }

    /// Saves cookies in the Netscape format yt-dlp reads.
    static func save(_ cookies: [HTTPCookie]) throws {
        var lines = ["# Netscape HTTP Cookie File"]
        for cookie in cookies where isInstagram(cookie.domain) {
            let expires = Int(cookie.expiresDate?.timeIntervalSince1970 ?? 0)
            lines.append([
                (cookie.isHTTPOnly ? "#HttpOnly_" : "") + cookie.domain,
                cookie.domain.hasPrefix(".") ? "TRUE" : "FALSE", cookie.path,
                cookie.isSecure ? "TRUE" : "FALSE", String(expires), cookie.name, cookie.value,
            ].joined(separator: "\t"))
        }
        let text = lines.joined(separator: "\n") + "\n"
        try Data(text.utf8).write(to: cookieFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var file = cookieFile
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try file.setResourceValues(values)
    }

    @MainActor
    static func signOut() async {
        try? FileManager.default.removeItem(at: cookieFile)
        let store = WKWebsiteDataStore.default()
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }

    static func isInstagram(_ domain: String) -> Bool {
        domain == "instagram.com" || domain.hasSuffix(".instagram.com")
    }
}

struct InstagramSignInView: View {
    @Environment(\.dismiss) private var dismiss
    var onSignedIn: () -> Void

    var body: some View {
        NavigationStack {
            InstagramWebView {
                onSignedIn()
                dismiss()
            }
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle("Instagram")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

private struct InstagramWebView: UIViewRepresentable {
    var onSignedIn: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onSignedIn) }

    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView()
        context.coordinator.store = view.configuration.websiteDataStore.httpCookieStore
        context.coordinator.store?.add(context.coordinator)
        view.load(URLRequest(url: URL(string: "https://www.instagram.com/accounts/login/")!))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.store?.remove(coordinator)
    }

    @MainActor
    final class Coordinator: NSObject, WKHTTPCookieStoreObserver {
        var store: WKHTTPCookieStore?
        private var finished = false
        private let onSignedIn: () -> Void

        init(_ onSignedIn: @escaping () -> Void) { self.onSignedIn = onSignedIn }

        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            cookieStore.getAllCookies { [weak self] cookies in
                guard let self, !finished,
                      cookies.contains(where: { $0.name == "sessionid" && !$0.value.isEmpty && InstagramAccount.isInstagram($0.domain) }),
                      (try? InstagramAccount.save(cookies)) != nil
                else { return }
                finished = true
                onSignedIn()
            }
        }
    }
}
