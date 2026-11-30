import AppKit
import SwiftUI
import DownlinkKit

/// What the app-update buttons do outside any one view: the manual check and its alerts, and
/// Restart to Update with its one question. All of this copy says "Downlink"; the engine's
/// says "torlink".
@MainActor
enum AppUpdateActions {
    /// Check for Updates…: an offer opens What's New in the main window; anything else is an alert.
    static func checkNow(_ model: AppModel, _ ui: MainWindowState, showMain: @escaping () -> Void) {
        Task {
            let updater = model.appUpdater
            switch await updater.check(manual: true) {
            case .offer:
                showWhatsNew(ui, showMain: showMain)
            case .upToDate:
                alert("Downlink is up to date",
                      "You have Downlink \(updater.runningVersion?.description ?? ""), the newest version.")
            case .couldNotCheck:
                alert("Couldn't check for updates", AppUpdateText.couldNotCheck)
            case .needsNewerMacOS:
                if let manifest = updater.manifest {
                    alert("Downlink \(manifest.version) is available", AppUpdateText.needsMacOS(manifest))
                }
            case .disabled:
                alert("Updates are off", updater.disabledReason ?? AppUpdateText.noBundle)
            }
        }
    }

    static func showWhatsNew(_ ui: MainWindowState, showMain: () -> Void) {
        showMain()
        NSApp.activate()
        ui.showingAppUpdate = true
    }

    /// Asks once when downloads are running (the same words as the quit alert), then stages,
    /// starts the swap and quits.
    static func restart(_ model: AppModel) {
        if let prompt = QuitPrompt.restart(activeDownloads: model.activeDownloadCount), !confirm(prompt) { return }
        Task { await model.appUpdater.restartToUpdate() }
    }

    static func confirm(_ prompt: QuitPrompt) -> Bool {
        let alert = NSAlert()
        alert.messageText = prompt.title
        alert.informativeText = prompt.message
        alert.addButton(withTitle: prompt.confirm)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func openNewestDownlink() { NSWorkspace.shared.open(AppInfo.releasesURL) }

    private static func alert(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}

/// The strip at the top of the main window, in every state (search, setup, engine failed). It
/// carries the accent tint so it never reads as the torlink update button.
struct AppUpdateBanner: View {
    @Environment(\.appModel) private var model
    @Environment(\.windowState) private var ui

    private var updater: AppUpdater { model.appUpdater }

    var body: some View {
        if let notice = updater.installNotice {
            strip(symbol: "checkmark.circle", tint: .downlink) {
                Text(notice)
                Spacer(minLength: 8)
                Button("OK") { updater.installNotice = nil }.buttonStyle(.link)
            }
        } else if let failure = updater.installFailure {
            strip(symbol: "exclamationmark.triangle", tint: .orange) {
                Text(failure.message).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let dmg = failure.diskImage {
                    Button("Open Disk Image") { NSWorkspace.shared.open(dmg) }
                }
                if updater.offeredVersion != nil {
                    Button("Try Again") { Task { await updater.install() } }
                }
                Button("Dismiss") { updater.installFailure = nil }.buttonStyle(.link)
            }
        } else if !updater.hidden {
            phaseStrip
        }
    }

    @ViewBuilder private var phaseStrip: some View {
        switch updater.phase {
        case .idle:
            EmptyView()
        case .offer(let manifest):
            strip(symbol: "arrow.down.circle", tint: .downlink) {
                Text("Downlink \(manifest.version) is available.")
                Spacer(minLength: 8)
                Button("What's New") { ui.showingAppUpdate = true }.buttonStyle(.link)
                Button("Later") { updater.later() }
                Button("Install") { Task { await updater.install() } }
            }
        case .downloading(let manifest, let received):
            strip(symbol: "arrow.down.circle", tint: .downlink) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(AppUpdateText.downloading(manifest, received: received)).monospacedDigit()
                    ProgressBar(fraction: Double(received) / Double(max(manifest.dmg.size, 1)), fill: .downlink, height: 4)
                        .frame(maxWidth: 260)
                }
                Spacer(minLength: 8)
                Button("Cancel") { updater.cancel() }
            }
        case .preparing(let manifest):
            strip(symbol: "arrow.down.circle", tint: .downlink) {
                ProgressView().controlSize(.small)
                Text("Preparing Downlink \(manifest.version)…")
                Spacer(minLength: 8)
            }
        case .ready(let manifest, _):
            strip(symbol: "checkmark.circle", tint: .downlink) {
                Text("Downlink \(manifest.version) is ready.")
                Spacer(minLength: 8)
                Button("Later") { updater.later() }
                Button("Restart to Update") { AppUpdateActions.restart(model) }
                    .buttonStyle(.borderedProminent)
            }
        case .failed(_, let failure):
            strip(symbol: "exclamationmark.triangle", tint: .orange) {
                Text(failure.message).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Later") { updater.later() }
                if failure.canRetry {
                    Button("Try Again") { Task { await updater.install() } }
                } else {
                    Button("Get the Newest Downlink") { AppUpdateActions.openNewestDownlink() }
                }
            }
        case .needsNewerMacOS(let manifest):
            strip(symbol: "info.circle", tint: .secondary) {
                Text(AppUpdateText.needsMacOS(manifest))
                Spacer(minLength: 8)
                Button("Dismiss") { updater.later() }.buttonStyle(.link)
            }
        }
    }

    private func strip<Content: View>(symbol: String, tint: Color, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
            content()
        }
        .font(.callout)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(tint.opacity(0.10))
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// What's New: the signed notes, then the same Install / Restart steps as the banner.
struct AppUpdateSheet: View {
    @Environment(\.appModel) private var model
    @Environment(\.dismiss) private var dismiss

    private var updater: AppUpdater { model.appUpdater }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let manifest = updater.manifest {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Downlink \(manifest.version) is available").font(.title3.weight(.semibold))
                    if let running = updater.runningVersion {
                        Text("You have \(running.description).").foregroundStyle(.secondary)
                    }
                }
                notes(manifest)
                Text(AppUpdateText.privacyNote)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                footer
            } else {
                Text("You have the newest Downlink.").font(.title3.weight(.semibold))
                HStack { Spacer(); Button("OK") { dismiss() }.keyboardShortcut(.defaultAction) }
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    @ViewBuilder private func notes(_ manifest: UpdateManifest) -> some View {
        if let notes = manifest.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            ScrollView {
                Text(ReleaseNotes.display(notes))
                    .textSelection(.enabled)
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .frame(maxHeight: 260)
            .fixedSize(horizontal: false, vertical: true)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            Link("Read about Downlink \(manifest.version) on GitHub", destination: updater.feed.releasePage(manifest.version))
        }
    }

    @ViewBuilder private var footer: some View {
        switch updater.phase {
        case .offer, .idle, .needsNewerMacOS:
            HStack {
                Spacer()
                Button("Later") { updater.later(); dismiss() }.keyboardShortcut(.cancelAction)
                if updater.offeredVersion != nil {
                    Button("Install") { Task { await updater.install() } }.keyboardShortcut(.defaultAction)
                }
            }
        case .downloading(let manifest, let received):
            VStack(alignment: .leading, spacing: 6) {
                ProgressBar(fraction: Double(received) / Double(max(manifest.dmg.size, 1)), fill: .downlink, height: 6)
                HStack {
                    Text(AppUpdateText.downloading(manifest, received: received))
                        .monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { updater.cancel() }.keyboardShortcut(.cancelAction)
                }
            }
        case .preparing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Preparing…").foregroundStyle(.secondary)
                Spacer()
            }
        case .ready:
            HStack {
                Spacer()
                Button("Later") { updater.later(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Restart to Update") { AppUpdateActions.restart(model) }.keyboardShortcut(.defaultAction)
            }
        case .failed(_, let failure):
            VStack(alignment: .leading, spacing: 10) {
                Label(failure.message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Later") { updater.later(); dismiss() }.keyboardShortcut(.cancelAction)
                    if failure.canRetry {
                        Button("Try Again") { Task { await updater.install() } }.keyboardShortcut(.defaultAction)
                    } else {
                        Button("Get the Newest Downlink") { AppUpdateActions.openNewestDownlink() }
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
    }
}

/// Settings: which Downlink this is, the daily-check toggle and a manual check.
struct AppUpdateSection: View {
    @Environment(\.appModel) private var model
    @Environment(\.windowState) private var ui
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var updater = model.appUpdater
        Section {
            LabeledContent("Downlink") {
                Text(updater.runningVersion?.description ?? "Development build")
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Toggle("Check for Downlink updates automatically", isOn: $updater.autoCheck)
                .disabled(updater.disabledReason != nil)
            HStack {
                Button(updater.checking ? "Checking…" : "Check for Updates…") {
                    AppUpdateActions.checkNow(model, ui) { openWindow(id: "main") }
                }
                .disabled(updater.checking || updater.disabledReason != nil)
                Spacer()
            }
            if let caption {
                Text(caption)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var caption: String? {
        if let reason = model.appUpdater.disabledReason { return reason }
        guard let last = model.appUpdater.lastChecked else { return nil }
        return "Last checked \(last.formatted(.relative(presentation: .named)))."
    }
}
