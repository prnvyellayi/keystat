import AppKit
import Carbon
import IOKit

/// Whether Secure Event Input is on, and which process holds it.
public struct SecureInputStatus: Equatable, Sendable {
    /// Some process has Secure Event Input on: a password field, or Terminal's Secure Keyboard Entry.
    /// Key events then never reach an event tap.
    public var active: Bool
    /// The process holding it, when the system reports one.
    public var pid: Int32?
    /// Bundle identifier of that process, when it is an app with one.
    public var bundleID: String?
    /// The app's name as the system shows it.
    public var appName: String?

    public static let unknownHolder = "unknown"

    public init(active: Bool, pid: Int32? = nil, bundleID: String? = nil, appName: String? = nil) {
        self.active = active
        self.pid = pid
        self.bundleID = bundleID
        self.appName = appName
    }

    /// What blind time is filed under: the bundle identifier, or "unknown".
    public var holder: String { bundleID ?? Self.unknownHolder }
}

public enum SecureInputProbe {
    public static func read() -> SecureInputStatus {
        guard IsSecureEventInputEnabled() else { return SecureInputStatus(active: false) }
        guard let pid = holderPID() else { return SecureInputStatus(active: true) }
        let app = NSRunningApplication(processIdentifier: pid)
        return SecureInputStatus(active: true, pid: pid, bundleID: app?.bundleIdentifier, appName: app?.localizedName)
    }

    /// The window server publishes the holder's PID in the console-user sessions on the IORegistry root.
    private static func holderPID() -> Int32? {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard root != MACH_PORT_NULL else { return nil }
        defer { IOObjectRelease(root) }
        guard let property = IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue(), let sessions = property as? [[String: Any]] else { return nil }
        for session in sessions {
            if let pid = (session["kCGSSessionSecureInputPID"] as? NSNumber)?.int32Value, pid > 0 { return pid }
        }
        return nil
    }
}
