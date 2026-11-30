import AppKit
import DownlinkKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel.shared

    /// The main window, handed over by `WindowAccessor`. Closing it quits even with the search
    /// or inspector window still open: no hidden seeding with nothing on screen.
    private weak var mainWindow: NSWindow?
    private var closeObserver: NSObjectProtocol?
    /// A quit is under way; a close it causes must not start a second one.
    private var quitting = false

    func adoptMainWindow(_ window: NSWindow) {
        guard window !== mainWindow else { return }
        mainWindow = window
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard self?.quitting == false else { return }
                // After the close finishes, so a cancelled quit sees the window gone and reopens it.
                Task { @MainActor in NSApp.terminate(nil) }
            }
        }
    }

    private let badge = DockBadgeView()

    /// Redraws the Dock badge from the poll's totals; re-arms itself after every change, so
    /// it adds no timer of its own.
    private func observeBadge() {
        withObservationTracking { updateBadge() } onChange: { [weak self] in
            Task { @MainActor in self?.observeBadge() }
        }
    }

    private func updateBadge() {
        let shown = model.dockBadge && model.enginePhase == .running
        let down = shown ? Format.rateCompact(model.totals.download) : ""
        let up = shown ? Format.rateCompact(model.totals.upload) : ""
        let badgeDown = down.isEmpty ? "" : "↓ " + down
        let badgeUp = up.isEmpty ? "" : "↑ " + up
        let tile = NSApp.dockTile
        guard !down.isEmpty || !up.isEmpty else {
            _ = badge.set(down: "", up: "")
            if tile.contentView != nil {
                tile.contentView = nil
                tile.display()
            }
            return
        }
        if tile.contentView == nil {
            badge.frame = NSRect(origin: .zero, size: tile.size)
            tile.contentView = badge
        }
        if badge.set(down: badgeDown, up: badgeUp) { tile.display() }
    }

    /// Shows the model's drive alerts, from whichever window asked, and hands back the button.
    private func observeAlerts() {
        withObservationTracking { _ = model.alert } onChange: { [weak self] in
            Task { @MainActor in
                self?.presentAlert()
                self?.observeAlerts()
            }
        }
    }

    private var presentedAlert: UUID?

    /// Loops so an alert that replaced this one while it was up is shown next.
    private func presentAlert() {
        while let request = model.alert, request.id != presentedAlert {
            presentedAlert = request.id
            let alert = NSAlert()
            alert.messageText = request.title
            alert.informativeText = request.message
            for button in request.buttons { alert.addButton(withTitle: button.rawValue) }
            if let cancel = request.buttons.firstIndex(of: .cancel), request.buttons.count > 1 {
                alert.buttons[cancel].keyEquivalent = "\u{1b}"
            }
            let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            let button = request.buttons.indices.contains(index) ? request.buttons[index] : .cancel
            guard model.alert?.id == request.id else { continue }
            if button == .openPrivacy { NSWorkspace.shared.open(DrivePrompts.privacySettingsURL) }
            if button == .elsewhere {
                // Cancelling the folder choice cancels the whole thing.
                let folder = Destinations.chooseFolder(title: "Download Somewhere Else", startingAt: model.downloadDir)
                model.answer(folder == nil ? .cancel : .elsewhere, folder: folder)
                continue
            }
            model.answer(button)
        }
    }

    /// Drives coming and going, forwarded to the model; a re-scan on activation catches any
    /// notification missed while the app was busy.
    private func observeVolumes() {
        let center = NSWorkspace.shared.notificationCenter
        let events: [(Notification.Name, @Sendable (URL) -> AppModel.VolumeEvent)] = [
            (NSWorkspace.willUnmountNotification, AppModel.VolumeEvent.willUnmount),
            (NSWorkspace.didUnmountNotification, AppModel.VolumeEvent.didUnmount),
            (NSWorkspace.didMountNotification, AppModel.VolumeEvent.didMount),
        ]
        for (name, event) in events {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
                let change = event(url)
                MainActor.assumeIsolated {
                    guard let model = self?.model else { return }
                    Task { await model.volumesChanged(change) }
                }
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let model = self?.model else { return }
                Task { await model.rescanVolumes() }
                Task { await model.appUpdater.checkIfDue() }
            }
        }
    }

    /// .torrent files double-clicked in Finder and magnet links clicked in a browser.
    func application(_ application: NSApplication, open urls: [URL]) {
        model.open(urls)
        // Show where it landed: the transfer list, in front.
        MainWindowState.shared.showingSearch = false
        NSApp.activate()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        observeBadge()
        model.onFinished = { _ in NSSound(named: "Glass")?.play() }
        observeAlerts()
        observeVolumes()
        // Downlink's own updates start now, never waiting for the engine: an update is how a
        // damaged bundle gets fixed.
        model.appUpdater.onRestart = {
            // AppKit refuses to quit while a sheet is up ("App termination blocked by modal sheet":
            // the owner's first real update, 2026-11-30, clicked from the What's New sheet).
            // Close any sheet, then quit on the next turn of the run loop.
            for window in NSApp.windows { while let sheet = window.attachedSheet { window.endSheet(sheet) } }
            DispatchQueue.main.async { NSApp.terminate(nil) }
            // The swap helper waits 30 s for this process to end; never leave it waiting. The
            // engine's lifeline pipe closes with us, so it still saves its state and stops.
            DispatchQueue.global().asyncAfter(deadline: .now() + 12) { _exit(0) }
        }
        Task { await model.appUpdater.start() }
        // Poll slower while no window can be seen (minimised, hidden, covered).
        NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.model.windowVisible = NSApp.windows.contains { $0.isVisible && $0.occlusionState.contains(.visible) }
            }
        }
    }

    /// Set by the window so a cancelled quit can bring it back after the close.
    var reopenWindow: (() -> Void)?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // A second request while the first is shutting down: the first one's reply ends the app.
        guard !quitting else { return .terminateCancel }
        // Restart to Update already asked, and its swap helper is waiting for this process to end.
        if !model.appUpdater.restartConfirmed, let prompt = QuitPrompt.quit(activeDownloads: model.activeDownloadCount),
           !AppUpdateActions.confirm(prompt) {
            if mainWindow?.isVisible != true { reopenWindow?() }
            return .terminateCancel
        }
        quitting = true
        // If the main thread is stuck (a drive that stopped answering froze a system panel, owner
        // 2026-11-29), the shutdown below can't run and the app hangs in "terminating". Exit from
        // a background queue after 6 s instead: the engine's lifeline pipe closes with us, so it
        // still saves its state and stops by itself.
        DispatchQueue.global().asyncAfter(deadline: .now() + 6) { _exit(0) }
        Task {
            await model.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
