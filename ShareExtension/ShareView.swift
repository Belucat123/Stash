import SwiftUI

/// Seen for a moment while Stash opens, or longer if something is wrong with the link.
struct ShareView: View {
    var model: ShareModel
    var open: () -> Void
    var cancel: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            switch model.state {
            case .loading: message("Opening Stash")
            case .added: message("Opening Stash")
            case .needsTap: message("Your video is ready to download", button: "Open Stash", action: open)
            case .noLink: message("No video link found", "Share a video from YouTube, Instagram or TikTok.", button: "Close", action: cancel)
            case .failed: message("Couldn’t pass on the link", "Close this and share the video again.", button: "Close", action: cancel)
            }
        }
        
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Theme.cream)
        .background(Dusk().ignoresSafeArea())
    }

    @ViewBuilder private func message(_ title: String, _ text: String? = nil, button: String? = nil, action: @escaping () -> Void = {}) -> some View {
        LogoArrow(size: 70).frame(width: 130, height: 130)
            .background(.white.opacity(0.22), in: .circle)
            .overlay { Circle().strokeBorder(.white.opacity(0.4), lineWidth: 1) }
            .padding(.bottom, 12)
        Text(title).font(.title2.weight(.bold))
        if let text { Text(text).multilineTextAlignment(.center).opacity(0.85) }
        if let button {
            Button(action: action) { Text(button).font(.headline).padding(.horizontal, 32).frame(minHeight: 50) }
                .buttonStyle(MarigoldButtonStyle()).padding(.top, 12)
        }
    }
}
