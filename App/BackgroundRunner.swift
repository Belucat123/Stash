import BackgroundTasks
import os
import UIKit

/// Keeps downloads going after the user leaves the app.
///
/// iOS 26 and later: a continued-processing task, for which iOS shows a progress display.
/// Earlier versions: the roughly 30 seconds of extra time iOS gives any app.
@MainActor
final class BackgroundRunner {
    private var assertion = UIBackgroundTaskIdentifier.invalid
    private var onExpire: (() -> Void)?
    private var active = false
    private var requested = false
    private var started = Date.now
    private var title = "Downloading"
    private var subtitle = DownloadStage.preparing.rawValue
    private var fraction = 0.0

    #if !targetEnvironment(macCatalyst)
    private static let identifier = (Bundle.main.bundleIdentifier ?? "") + ".downloads"
    private var registered = false
    private var continuedTask: BGTask?
    #endif

    func begin(onExpire: @escaping () -> Void) {
        self.onExpire = onExpire
        active = true
        requested = false
        started = .now
        title = "Downloading"
        subtitle = DownloadStage.preparing.rawValue
        fraction = 0
        assertion = UIApplication.shared.beginBackgroundTask(withName: "Downloads") { [weak self] in
            // Let go of the short extension. A continued-processing task may still be running.
            MainActor.assumeIsolated { self?.releaseAssertion() }
        }
    }

    /// Asks for more time when the user leaves during a long download. Asking makes iOS show a
    /// progress display that apps can't turn off, so short downloads do without.
    func leavingApp() {
        #if !targetEnvironment(macCatalyst)
        guard active, !requested, #available(iOS 26.0, *) else { return }
        let elapsed = Date.now.timeIntervalSince(started)
        let remaining = fraction > 0.02 ? elapsed / fraction * (1 - fraction) : .infinity
        if remaining > 15, elapsed > 6 || fraction > 0.02 { requestContinuedProcessing() }
        #endif
    }

    func update(title: String, stage: DownloadStage, fraction: Double?) {
        self.title = title
        subtitle = stage.rawValue
        if let fraction { self.fraction = fraction }
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) { showProgress() }
        #endif
    }

    func end() {
        active = false
        onExpire = nil
        releaseAssertion()
        #if !targetEnvironment(macCatalyst)
        continuedTask?.setTaskCompleted(success: true)
        continuedTask = nil
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier)
        #endif
    }

    private func releaseAssertion() {
        guard assertion != .invalid else { return }
        UIApplication.shared.endBackgroundTask(assertion)
        assertion = .invalid
    }

    #if !targetEnvironment(macCatalyst)
    @available(iOS 26.0, *)
    private func requestContinuedProcessing() {
        if !registered {
            registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: .main) { [weak self] task in
                MainActor.assumeIsolated { self?.started(task) }
            }
        }
        guard registered else { return }
        requested = true
        let request = BGContinuedProcessingTaskRequest(identifier: Self.identifier, title: title, subtitle: subtitle)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Not fatal: the short extension from begin() still applies.
            Logger(subsystem: "Stash", category: "Background").error("Continued processing refused: \(error)")
        }
    }

    @available(iOS 26.0, *)
    private func started(_ task: BGTask) {
        guard active, let task = task as? BGContinuedProcessingTask else {
            task.setTaskCompleted(success: true)
            return
        }
        task.progress.totalUnitCount = 1000
        task.expirationHandler = { [weak self] in
            Task { @MainActor in
                guard let self, self.continuedTask != nil else { return }
                self.continuedTask?.setTaskCompleted(success: false)
                self.continuedTask = nil
                self.onExpire?()
            }
        }
        continuedTask = task
        showProgress()
    }

    @available(iOS 26.0, *)
    private func showProgress() {
        guard let task = continuedTask as? BGContinuedProcessingTask else { return }
        task.progress.completedUnitCount = Int64(fraction * 1000)
        if task.title != title || task.subtitle != subtitle { task.updateTitle(title, subtitle: subtitle) }
    }
    #endif
}
