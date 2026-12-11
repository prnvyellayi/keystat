import Foundation
import KeystatCore
import UserNotifications

/// Posts break reminders, fatigue nudges and the weekly report as local notifications and keeps
/// track of whether they can arrive.
///
/// macOS is asked for permission to notify only when the person turns one of them on, never
/// at launch. Main thread only; the system's callbacks are brought back to the main queue.
final class BreakNotifier: NSObject, UNUserNotificationCenterDelegate {
    /// What `AgentState.breakReminderStatus` should say. Changes are announced through `onChange`.
    private(set) var status = "off" {
        didSet { if status != oldValue { onChange?() } }
    }
    var onChange: (() -> Void)?
    /// Called when the person clicks the weekly report's notification.
    var onOpenReport: (() -> Void)?

    private static let weeklyReportIdentifier = "app.keystat.weekly-report"

    private var enabled = false

    static let unavailable = "unavailable: Keystat is not running from its app bundle, so macOS will not let it notify"
    static let denied = "denied: turn on notifications for Keystat in System Settings → Notifications"
    static let notAsked = "not asked: macOS has not been asked to allow notifications; turn the setting off and on again while Keystat is running"

    /// The notification centre, or nil outside an app bundle, where asking for it would crash.
    private var center: UNUserNotificationCenter? {
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundlePath.hasSuffix(".app") else { return nil }
        let center = UNUserNotificationCenter.current()
        if center.delegate == nil { center.delegate = self }
        return center
    }

    /// Follows the settings. `enabled` is true while any notification is switched on. `turnedOn`
    /// is true when the person has just switched one on, which is the one moment macOS is asked
    /// for permission.
    func settingChanged(enabled: Bool, turnedOn: Bool) {
        self.enabled = enabled
        guard enabled else {
            status = "off"
            return
        }
        guard let center else {
            status = Self.unavailable
            return
        }
        guard turnedOn else {
            refresh()
            return
        }
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            DispatchQueue.main.async {
                guard let self, self.enabled else { return }
                if let error {
                    self.status = "error: macOS refused the request to notify: \(error.localizedDescription)"
                } else {
                    self.status = granted ? "on" : Self.denied
                }
            }
        }
    }

    /// Reads the permission again: it can be changed in System Settings at any time.
    func refresh() {
        guard enabled else { return }
        guard let center else {
            status = Self.unavailable
            return
        }
        center.getNotificationSettings { [weak self] settings in
            let authorization = settings.authorizationStatus
            DispatchQueue.main.async {
                guard let self, self.enabled else { return }
                switch authorization {
                case .authorized, .provisional: self.status = "on"
                case .denied: self.status = Self.denied
                case .notDetermined: self.status = Self.notAsked
                default: self.status = "unknown"
                }
            }
        }
    }

    /// Posts the reminder. Its text holds the minute count and nothing else about the typing.
    func post(minutes: Int) {
        deliver(identifier: "app.keystat.break", title: "Time for a break", body: BreakTracker.message(minutes: minutes))
    }

    /// Posts the fatigue nudge. Its text is fixed; nothing in it comes from the typing.
    func postFatigue() {
        deliver(identifier: "app.keystat.fatigue", title: "Time for a break?", body: FatigueDetector.message)
    }

    /// Posts the weekly report. The text holds totals for the week and the report's tip, which may
    /// name one letter pair; nothing else in it comes from the typing.
    func postWeeklyReport(body: String) {
        deliver(identifier: Self.weeklyReportIdentifier, title: WeeklyReportNotice.title, body: body)
    }

    /// One identifier per kind of notification, so a new one replaces an old one still on screen.
    private func deliver(identifier: String, title: String, body: String) {
        guard enabled, let center else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        center.add(request) { [weak self] error in
            DispatchQueue.main.async {
                guard let self, self.enabled else { return }
                if let error {
                    self.status = "error: macOS did not accept the notification: \(error.localizedDescription)"
                } else {
                    self.refresh()
                }
            }
        }
    }

    /// Show the notification even while a Keystat window is in front.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    /// A click on the weekly report's notification opens the dashboard.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let identifier = response.notification.request.identifier
        let clicked = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        DispatchQueue.main.async { [weak self] in
            if clicked, identifier == Self.weeklyReportIdentifier { self?.onOpenReport?() }
            completionHandler()
        }
    }
}
