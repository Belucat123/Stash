import AVFoundation
import SwiftUI

/// The downloaded video, playing silently, or its cover for audio. Tells its content whether
/// it's too wide to fill the screen without losing the sides.
struct FinishedPicture<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ratio: CGFloat?
    private let item: SavedMedia
    private let cover: UIImage?
    private let content: (Bool, AnyView, AnyView) -> Content

    init(item: SavedMedia, @ViewBuilder content: @escaping (_ isWide: Bool, _ picture: AnyView, _ backdrop: AnyView) -> Content) {
        self.item = item
        self.content = content
        cover = item.artwork.flatMap(UIImage.init(data:))
    }

    var body: some View {
        let ratio = ratio ?? 9 / 16
        content(item.kind == .mp4 && ratio > 0.8, AnyView(picture(ratio)), AnyView(backdrop))
            .task {
                guard item.kind == .mp4, let file = item.files.first,
                      let track = try? await AVURLAsset(url: file).loadTracks(withMediaType: .video).first,
                      let (size, turn) = try? await track.load(.naturalSize, .preferredTransform) else { return }
                let shown = size.applying(turn)
                if shown.height != 0 { self.ratio = abs(shown.width / shown.height) }
            }
    }

    @ViewBuilder private func picture(_ ratio: CGFloat) -> some View {
        if item.kind == .mp4, !reduceMotion, let file = item.files.first {
            if ratio > 0.8 {
                LoopingVideo(file: file).aspectRatio(ratio, contentMode: .fit).accessibilityHidden(true)
            } else {
                // The cover shows until the first frame is ready.
                Color.clear.background { still }.overlay { LoopingVideo(file: file) }.accessibilityHidden(true)
            }
        } else if ratio > 0.8, let cover {
            Image(uiImage: cover).resizable().scaledToFit().accessibilityHidden(true)
        } else {
            still
        }
    }

    private var still: some View {
        ZStack {
            Dusk()
            if let cover { Image(uiImage: cover).resizable().scaledToFill() }
        }
        .accessibilityHidden(true)
    }

    private var backdrop: some View {
        Color.clear.overlay { still }.clipped().blur(radius: 40, opaque: true).overlay(.black.opacity(0.15))
    }
}

private struct LoopingVideo: UIViewRepresentable {
    var file: URL

    func makeUIView(context: Context) -> PlayerView { PlayerView(file: file) }
    func updateUIView(_ view: PlayerView, context: Context) {}

    final class PlayerView: UIView {
        private let player = AVQueuePlayer()
        private var looper: AVPlayerLooper?
        private var returning: NSObjectProtocol?

        override class var layerClass: AnyClass { AVPlayerLayer.self }

        init(file: URL) {
            super.init(frame: .zero)
            // Silent, and must never stop music playing in another app.
            try? AVAudioSession.sharedInstance().setCategory(.ambient)
            player.isMuted = true
            player.preventsDisplaySleepDuringVideoPlayback = false
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: file))
            (layer as? AVPlayerLayer)?.player = player
            (layer as? AVPlayerLayer)?.videoGravity = .resizeAspectFill
            player.play()
            // iOS pauses it whenever Stash leaves the screen.
            returning = NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak player] _ in player?.play() }
        }

        required init?(coder: NSCoder) { nil }

        deinit { returning.map(NotificationCenter.default.removeObserver) }
    }
}
