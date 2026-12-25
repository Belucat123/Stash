import SwiftUI

/// The whole app: one picture, one big glass button. The button shows the download, then shares it.
struct HomeView: View {
    @Environment(Library.self) private var library
    @Environment(DownloadQueue.self) private var queue
    @Environment(\.openURL) private var openURL
    @State private var showingSettings = false
    @State private var detail: FailureText?

    private var job: Job? { queue.jobs.first { !$0.isFailed } ?? queue.jobs.last }

    var body: some View {
        @Bindable var library = library
        ZStack {
            if let job { downloading(job) } else if let item = library.latest, item.isDone != true { finished(item) } else { idle }
        }
        .foregroundStyle(.white)
        .animation(.smooth, value: job?.id)
        .animation(.smooth, value: library.latest?.id)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showingSettings) { SettingsView() }
        .sheet(item: $detail) { FailureDetail(text: $0.text) }
        .sheet(item: $library.sharing) { ShareSheet(item: $0).presentationDetents([.medium, .large]) }
        .onChange(of: library.sharing?.id) { _, new in
            guard new != nil else { return }
            showingSettings = false
            detail = nil
        }
        .sensoryFeedback(trigger: library.sharing?.id) { _, new in new == nil ? nil : .success }
    }

    // MARK: The three things it can show

    private var idle: some View {
        layout {
            Dusk()
        } corner: {
            EmptyView()
        } middle: {
            message("Share a video to Stash", "In Instagram, TikTok or YouTube, tap Share and choose Stash.")
        } button: {
            LogoArrow(size: 88).glassCircle()
        } below: {
            EmptyView()
        }
    }

    private func downloading(_ job: Job) -> some View {
        layout {
            Dusk()
            AsyncImage(url: job.thumbnail) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
                .fillingScreen().blur(radius: 30, opaque: true).overlay(.black.opacity(0.28)).opacity(job.thumbnail == nil ? 0 : 1)
        } corner: {
            if case .failed(_, let log?) = job.status {
                pill("Details", "text.alignleft") { detail = FailureText(text: "\(job.request.url.absoluteString)\n\n\(log)") }
            }
        } middle: {
            if case .failed(let reason, _) = job.status {
                message("Didn’t download", reason)
            } else {
                message(job.title ?? "", nil)
            }
        } button: {
            if job.isFailed {
                Button { queue.retry(job) } label: { circleLabel("arrow.clockwise", "Try again").glassCircle() }
            } else {
                let progress: JobProgress? = if case .running(let now) = job.status { now } else { nil }
                ProgressCircle(stage: progress?.stage, fraction: progress?.fraction)
            }
        } below: {
            underButton(job.isFailed ? "Dismiss" : "Cancel") { queue.remove(job) }
        }
    }

    private func finished(_ item: SavedMedia) -> some View {
        FinishedPicture(item: item) { isWide, picture, backdrop in
            layout {
                if isWide { backdrop } else { picture.fillingScreen() }
            } corner: {
                if item.inGallery {
                    pill("Show in gallery", "photo.on.rectangle") {
                        // Opens Photos. iOS has no way to open one particular video there.
                        if let photos = URL(string: "photos-redirect://") { openURL(photos) }
                    }
                } else if item.kind == .mp4 {
                    pill("Allow gallery", "exclamationmark.triangle") {
                        if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
                    }
                }
            } middle: {
                if isWide { picture.clipShape(.rect(cornerRadius: 24, style: .continuous)).shadow(color: .black.opacity(0.35), radius: 24, y: 12) }
            } button: {
                Button { library.sharing = item } label: { circleLabel("square.and.arrow.up", "Share").glassCircle() }
            } below: {
                if let source = item.source, let back = source.appURL {
                    underButton("Back to \(source.rawValue)") {
                        openURL(back) { opened in if opened { library.finishWithLatest() } }
                    }
                }
            }
        }
        .id(item.id)
    }

    // MARK: Pieces

    private func layout(
        @ViewBuilder backdrop: () -> some View, @ViewBuilder corner: () -> some View, @ViewBuilder middle: () -> some View,
        @ViewBuilder button: () -> some View, @ViewBuilder below: () -> some View
    ) -> some View {
        VStack(spacing: 0) {
            HStack {
                corner()
                Spacer()
                Button { showingSettings = true } label: {
                    Image(systemName: "gearshape").font(.title3.weight(.medium)).frame(width: 48, height: 48).glass(in: .circle)
                }
                .accessibilityLabel("Settings")
            }
            .frame(minHeight: 48)
            VStack { middle() }.frame(maxWidth: 560, maxHeight: .infinity).padding(.vertical, 20)
            button()
            VStack { below() }.frame(height: 50).padding(.top, 18)
        }
        .buttonStyle(GlassPressStyle())
        .padding(.horizontal, 22)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .background {
            ZStack {
                backdrop()
                // Keeps white text readable on bright videos.
                LinearGradient(stops: [
                    .init(color: .black.opacity(0.42), location: 0), .init(color: .clear, location: 0.2),
                    .init(color: .clear, location: 0.55), .init(color: .black.opacity(0.5), location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
            .ignoresSafeArea()
        }
    }

    private func message(_ title: String, _ text: String?) -> some View {
        VStack(spacing: 10) {
            Spacer()
            Text(title).font(.title2.weight(.semibold)).lineLimit(3)
            if let text { Text(text).font(.body).opacity(0.9) }
        }
        .multilineTextAlignment(.center)
        .shadow(color: .black.opacity(0.35), radius: 8)
        .padding(.horizontal, 12)
    }

    private func circleLabel(_ symbol: String, _ text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 42, weight: .medium))
            Text(text).font(.title3.weight(.semibold))
        }
    }

    private func pill(_ text: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(text, systemImage: symbol).font(.subheadline.weight(.semibold)).padding(.horizontal, 18).frame(height: 48).glass(in: .capsule)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    /// As wide as the big button above it.
    private func underButton(_ text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 10)
                .frame(width: GlassSize.circle, height: 50).glass(in: .capsule)
        }
    }
}

// MARK: Glass

private enum GlassSize { static let circle: CGFloat = 168 }

private extension View {
    /// Liquid Glass, or the closest thing before iOS 26.
    @ViewBuilder func glass(in shape: some Shape) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.clear.tint(.black.opacity(0.12)).interactive(), in: shape).contentShape(shape)
        } else {
            background(.ultraThinMaterial, in: shape).contentShape(shape)
        }
    }

    func glassCircle() -> some View {
        dynamicTypeSize(...DynamicTypeSize.xLarge).frame(width: GlassSize.circle, height: GlassSize.circle).glass(in: .circle)
    }

    /// Covers the screen without pushing the layout wider.
    func fillingScreen() -> some View {
        Color.clear.overlay { self }.clipped()
    }
}

private struct GlassPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.96 : 1).animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

/// The big button while it's still filling up.
private struct ProgressCircle: View {
    var stage: DownloadStage?
    var fraction: Double?

    private var caption: String {
        switch stage {
        case .downloading: "Downloading"
        case .merging, .converting: "Finishing"
        case .preparing, nil: "Starting"
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            if let fraction {
                Text(fraction.formatted(.percent.precision(.fractionLength(0)))).font(.system(size: 38, weight: .semibold)).monospacedDigit()
            } else {
                ProgressView().controlSize(.large).tint(.white).frame(height: 46)
            }
            Text(caption).font(.subheadline.weight(.semibold))
        }
        .glassCircle()
        .overlay {
            Circle().trim(from: 0, to: min(max(fraction ?? 0, 0), 1)).stroke(.white, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90)).padding(2.5).animation(.linear(duration: 0.25), value: fraction)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The system share menu. SwiftUI's ShareLink can't open by itself.
private struct ShareSheet: UIViewControllerRepresentable {
    var item: SavedMedia

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let sheet = UIActivityViewController(activityItems: item.files, applicationActivities: nil)
        if item.inGallery { sheet.excludedActivityTypes = [.saveToCameraRoll] }  // It would be there twice.
        return sheet
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private extension Site {
    /// Brings the site's own app to the front. Nil if it isn't installed.
    /// iOS doesn't tell Stash which app a link was shared from, so this goes by the link.
    @MainActor var appURL: URL? {
        let schemes = switch self {
        case .instagram: ["instagram"]
        case .tiktok: ["snssdk1233", "snssdk1180", "tiktok"]
        case .youtube: ["youtube"]
        }
        return schemes.compactMap { URL(string: "\($0)://") }.first(where: UIApplication.shared.canOpenURL)
    }
}

private struct FailureText: Identifiable {
    var id = UUID()
    var text: String
}

private struct FailureDetail: View {
    @Environment(\.dismiss) private var dismiss
    var text: String

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding()
            }
            .navigationTitle("Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { ShareLink(item: text) }
            }
        }
    }
}
