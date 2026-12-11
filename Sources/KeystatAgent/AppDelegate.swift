import AppKit
import Carbon
import KeystatCore
import KeystatStore
import KeystatUI
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static let openDashboard = Notification.Name("app.keystat.open-dashboard")
    static let showPanel = Notification.Name("app.keystat.show-panel")

    private var capture: CaptureController?
    private var statusItem: StatusItemController?
    private var hotKey: GlobalHotKey?
    private var dashboardWindow: NSWindow?
    private var dashboardModel: DashboardModel?
    private var onboardingWindow: NSWindow?
    private var boardsSync: BoardsSync?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let capture: CaptureController
        do {
            capture = try CaptureController(store: Store())
        } catch {
            // Without the database nothing can work. Say why and stop, instead of running blind.
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = "Keystat can't open its database"
            alert.informativeText = "\(Store.defaultURL.path)\n\n\(error)"
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        self.capture = capture

        let statusItem = StatusItemController(capture: capture)
        statusItem.onOpenDashboard = { [weak self] showStore in self?.showDashboard(section: showStore ? .store : .overview) }
        statusItem.onGrantPermission = { [weak self] in self?.showOnboarding() }
        self.statusItem = statusItem

        capture.onChange = { [weak self] in
            self?.statusItem?.refresh()
            self?.statusItem?.dataChanged()
            self?.permissionMayHaveChanged()
        }
        capture.onBurstStarted = { [weak statusItem] in statusItem?.burstStarted() }
        capture.onOpenDashboard = { [weak self] in self?.showDashboard(section: .overview) }
        capture.start()
        boardsSync = BoardsSync(databaseURL: capture.store.url)
        boardsSync?.start()

        // ⌃⌥⌘P pauses and resumes from anywhere.
        hotKey = GlobalHotKey(keyCode: UInt32(kVK_ANSI_P), modifiers: UInt32(controlKey | optionKey | cmdKey)) { [weak statusItem] in
            statusItem?.togglePause()
        }
        if hotKey == nil {
            NSLog("Keystat: could not register the ⌃⌥⌘P pause hotkey; another app may own it")
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Self.openDashboard, object: nil, queue: .main
        ) { [weak self] _ in self?.showDashboard(section: .overview) }
        DistributedNotificationCenter.default().addObserver(
            forName: Self.showPanel, object: nil, queue: .main
        ) { [weak self] _ in self?.statusItem?.showPanel() }

        if capture.settings.consentedAt == nil {
            showOnboarding()
        } else if !capture.state.permissionGranted {
            // Consent was given earlier (for example in `keystat setup`); ask macOS for the permission.
            capture.consentAndRequestPermission()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        capture?.shutdown()
    }

    /// Opening the app again (Finder, Spotlight) drops the menu-bar panel down. No window opens.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        statusItem?.showPanel()
        return false
    }

    // MARK: - Windows

    private func showDashboard(section: DashboardSection) {
        guard let capture else { return }
        // Rebuilt each time so it opens on the requested section with fresh numbers. Closing
        // releases the previous one through `windowWillClose`.
        dashboardWindow?.close()
        let model = DashboardModel(store: capture.store)
        dashboardModel = model
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
        )
        window.title = "Keystat"
        window.contentView = NSHostingView(rootView: DashboardView(model: model, section: section))
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        dashboardWindow = window
        present(window)
    }

    private func showOnboarding() {
        guard let capture else { return }
        onboardingWindow?.close()
        let window = NSWindow(
            contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.title = "Welcome to Keystat"
        window.contentView = NSHostingView(rootView: OnboardingView(
            permissionGranted: capture.state.permissionGranted,
            onContinue: { [weak self] in
                capture.consentAndRequestPermission()
                if !capture.state.permissionGranted {
                    NSWorkspace.shared.open(SystemProbes.inputMonitoringSettingsURL)
                }
                self?.onboardingWindow?.close()
            },
            onQuit: { NSApp.terminate(nil) }
        ))
        window.isReleasedWhenClosed = false
        window.center()
        onboardingWindow = window
        present(window)
    }

    private func present(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// A closed dashboard keeps nothing: the window, its hosting view and the model are let go.
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === dashboardWindow else { return }
        window.delegate = nil
        dashboardWindow = nil
        dashboardModel = nil
        // The window is still closing. Hold it until this turn of the run loop is over, then drop
        // its view tree with it.
        DispatchQueue.main.async {
            window.contentView = nil
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        dashboardModel?.reload()
    }

    private func permissionMayHaveChanged() {
        if dashboardWindow?.isVisible == true, dashboardModel?.agent?.permissionGranted != capture?.state.permissionGranted {
            dashboardModel?.reload()
        }
    }
}
