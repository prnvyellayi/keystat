import AppKit

// One agent per login session. A second launch asks the first to show its menu-bar panel, then exits.
if let bundleID = Bundle.main.bundleIdentifier {
    let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
    if !others.isEmpty {
        DistributedNotificationCenter.default().postNotificationName(
            AppDelegate.showPanel, object: nil, userInfo: nil, deliverImmediately: true
        )
        exit(0)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
// Menu-bar agent: no Dock icon.
app.setActivationPolicy(.accessory)
app.run()
