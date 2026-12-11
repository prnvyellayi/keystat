import AppKit
import KeystatCore
import KeystatStore
import KeystatSystem
import ServiceManagement

/// Owns the event tap, the engine and the store, and decides when capture is on.
///
/// Capture is on only when all of these hold: the person accepted the privacy rules, macOS granted
/// Input Monitoring, capture is not paused, and the frontmost app is not excluded. Otherwise the tap
/// is disabled and receives nothing.
///
/// Main thread only.
final class CaptureController {
    let store: Store
    private let engine: TypingEngine
    private let tap = EventTap()

    private(set) var settings: UserSettings
    private(set) var state: AgentState
    /// Today's saved totals, refreshed after each flush.
    private(set) var today = Totals.zero
    private(set) var frontmostName: String?
    /// Secure Event Input as last polled.
    private(set) var secureInput = SecureInputStatus(active: false)

    /// Called when anything the menu bar shows may have changed.
    var onChange: (() -> Void)?
    /// Called when the person clicks the weekly report's notification.
    var onOpenDashboard: (() -> Void)?
    /// Called when a burst begins, so the menu bar can start its live readout.
    var onBurstStarted: (() -> Void)?

    private var frontmostBundleID: String? {
        didSet { rememberWorkApp() }
    }
    private var lastWorkApp: (bundleID: String?, name: String?)?
    private var idleTimer: Timer?
    private var housekeepingTimer: Timer?
    private var secureInputTimer: Timer?
    private var blindTime = BlindTimeTracker()
    private var breaks = BreakTracker()
    private var fatigue = FatigueDetector()
    private let breakNotifier = BreakNotifier()
    private let folderSync = FolderSyncScheduler()
    private let widgets = WidgetSnapshotWriter()
    private var lastBreakStatusCheck = Date.distantPast
    /// Keyboards the system lists as attached, as of the last housekeeping pass.
    private var attachedKeyboards: [AttachedKeyboard] = []
    private var keyboardLabeler = KeyboardLabeler()
    /// Consent, permission, not paused, frontmost app not excluded: capture is on unless secure input hides the keys.
    private var captureWanted = false
    private var lastFlush = Date()
    private var lastWrittenState: AgentState?
    private var observers: [NSObjectProtocol] = []

    private static let flushInterval: TimeInterval = 30
    private static let secureInputPollInterval: TimeInterval = 2

    init(store: Store) throws {
        self.store = store
        settings = try store.loadSettings()
        engine = TypingEngine(checker: SpellWordChecker(), gapThreshold: settings.gapThreshold)
        state = AgentState(pid: ProcessInfo.processInfo.processIdentifier, startedAt: Date(), appPath: Bundle.main.bundlePath)
        tap.onKey = { [weak self] in self?.received($0) }
        tap.keyboardLabel = { [weak self] type in self?.keyboardLabel(eventType: type) }
        do {
            keyboardLabeler.builtInType = try store.builtInKeyboardType()
        } catch {
            fail("Could not read the built-in keyboard's type: \(error)")
        }
        attachedKeyboards = KeyboardProbe.attachedKeyboards()
        breaks.thresholdMinutes = settings.breakAfterMinutes
        breakNotifier.onChange = { [weak self] in self?.breakStatusChanged() }
        breakNotifier.onOpenReport = { [weak self] in self?.onOpenDashboard?() }
        engine.kindHint = { [weak self] start, end in self?.editorVerdict(burstStart: start, burstEnd: end) }
    }

    /// Names the keyboard a key event came from. The built-in keyboard's type is learned while it
    /// is the only keyboard attached and kept in the store, so it is still known after a restart
    /// with an external keyboard plugged in.
    private func keyboardLabel(eventType: Int) -> String? {
        let known = keyboardLabeler.builtInType
        let label = keyboardLabeler.label(eventType: eventType, attached: attachedKeyboards)
        if let learned = keyboardLabeler.builtInType, learned != known {
            do {
                try store.setBuiltInKeyboardType(learned)
            } catch {
                fail("Could not save the built-in keyboard's type: \(error)")
            }
        }
        return label
    }

    /// What the editor extension says a burst was. Nil outside coding apps, and whenever no
    /// extension is vouching, so the engine's own judgement stands.
    private func editorVerdict(burstStart: Date, burstEnd: Date) -> TypingKind? {
        // The engine asks while the burst's mode is still current, also when a mode switch ends the burst.
        guard engine.mode?.id == Mode.coding.id else { return nil }
        let now = Date()
        return EditorHintReader.newest(now: now)?.verdict(burstStart: burstStart, burstEnd: burstEnd, now: now)
    }

    /// For `keystat status`: whether an editor extension is vouching right now, and for which language.
    private func refreshEditorExtension() {
        let now = Date()
        if let hint = EditorHintReader.newest(now: now), hint.focused, hint.isFresh(now: now) {
            state.editorExtension = hint.language ?? "connected"
        } else {
            state.editorExtension = nil
        }
    }

    /// The app the person is working in: the frontmost one, or the one before it while Keystat's
    /// own panel or window is in front. For display only; capture always follows the real frontmost app.
    var workApp: (name: String?, resolution: AppResolution) {
        let app = lastWorkApp ?? (bundleID: frontmostBundleID, name: frontmostName)
        return (app.name, settings.rules.resolve(bundleID: app.bundleID))
    }

    private func rememberWorkApp() {
        guard frontmostBundleID?.lowercased() != ModeRules.ownBundleID else { return }
        lastWorkApp = (frontmostBundleID, frontmostName)
    }

    var liveBurst: LiveBurst? { engine.liveBurst }
    var currentMode: Mode? { engine.mode }
    /// Capture would be on, but another app's secure input is hiding the keys.
    var isBlind: Bool { secureInput.active && captureWanted }

    func start() {
        let workspace = NSWorkspace.shared
        let front = workspace.frontmostApplication
        // Name first: setting the bundle identifier records the pair as the app being worked in.
        frontmostName = front?.localizedName
        frontmostBundleID = front?.bundleIdentifier

        observers.append(workspace.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.frontmostName = app?.localizedName
            self?.frontmostBundleID = app?.bundleIdentifier
            self?.apply()
        })
        // Close the burst and save before the Mac sleeps or the session is switched away.
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            observers.append(workspace.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.finishBurst()
                // The monotonic clock stops while the Mac sleeps, so the gap would go unseen.
                self?.breaks.endSession()
                self?.fatigue.endSession()
            })
        }
        let distributed = DistributedNotificationCenter.default()
        observers.append(distributed.addObserver(forName: Store.settingsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.reloadSettings()
        })
        observers.append(distributed.addObserver(forName: SystemProbes.inputSourceChanged, object: nil, queue: .main) { [weak self] _ in
            self?.apply()
        })

        let idle = Timer(timeInterval: 1e9, repeats: true) { [weak self] _ in self?.finishBurst() }
        idle.fireDate = .distantFuture
        RunLoop.main.add(idle, forMode: .common)
        idleTimer = idle

        let housekeeping = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.housekeeping() }
        housekeeping.tolerance = 1
        RunLoop.main.add(housekeeping, forMode: .common)
        housekeepingTimer = housekeeping

        let secure = Timer(timeInterval: Self.secureInputPollInterval, repeats: true) { [weak self] _ in self?.pollSecureInput() }
        secure.tolerance = 0.5
        RunLoop.main.add(secure, forMode: .common)
        secureInputTimer = secure

        refreshToday()
        writeWidgetSnapshot()
        applyLoginItem()
        // At launch the permission to notify is only read, never asked for.
        breakNotifier.settingChanged(enabled: Self.wantsNotifications(settings), turnedOn: false)
        state.breakReminderStatus = breakNotifier.status
        apply()
    }

    /// Saves what is pending. Call before the app quits.
    func shutdown() {
        tap.setEnabled(false)
        engine.setMode(nil)
        flush()
        state.tapRunning = false
        state.modeID = nil
        writeState(force: true)
    }

    // MARK: - Settings

    func update(_ change: (inout UserSettings) -> Void) {
        let before = settings
        do {
            settings = try store.updateSettings(change)
        } catch {
            fail("Could not save settings: \(error)")
        }
        settingsApplied(before: before)
    }

    func reloadSettings() {
        do {
            let loaded = try store.loadSettings()
            guard loaded != settings else { return }
            let before = settings
            settings = loaded
            settingsApplied(before: before)
        } catch {
            fail("Could not read settings: \(error)")
        }
    }

    private func settingsApplied(before: UserSettings) {
        engine.gapThreshold = settings.gapThreshold
        // The widgets show the goal and name the modes.
        if settings.dailyGoal != before.dailyGoal || settings.rules != before.rules { widgets.markDirty() }
        applyLoginItem()
        breaks.thresholdMinutes = settings.breakAfterMinutes
        // Going from off to on is the person turning a notification on: the moment to ask macOS.
        let turnedOn = Self.notificationsOn(settings).subtracting(Self.notificationsOn(before))
        if !turnedOn.isEmpty || Self.wantsNotifications(settings) != Self.wantsNotifications(before) {
            breakNotifier.settingChanged(enabled: Self.wantsNotifications(settings), turnedOn: !turnedOn.isEmpty)
            state.breakReminderStatus = breakNotifier.status
        }
        apply()
    }

    /// The notifications the person has switched on, by name.
    private static func notificationsOn(_ settings: UserSettings) -> Set<String> {
        var on: Set<String> = []
        if settings.breakAfterMinutes != nil { on.insert("breaks") }
        if settings.fatigueNudges { on.insert("fatigue") }
        if settings.weeklyReportNotification { on.insert("weekly report") }
        return on
    }

    private static func wantsNotifications(_ settings: UserSettings) -> Bool {
        !notificationsOn(settings).isEmpty
    }

    /// The notifier learned whether reminders can arrive; pass it on to `keystat status`.
    private func breakStatusChanged() {
        state.breakReminderStatus = breakNotifier.status
        writeState()
        onChange?()
    }

    /// Records consent to the privacy rules and asks macOS for Input Monitoring.
    func consentAndRequestPermission() {
        if settings.consentedAt == nil {
            update { $0.consentedAt = Date() }
        }
        if !CGPreflightListenEventAccess() {
            // Shows the system prompt the first time, and lists the app under Input Monitoring.
            CGRequestListenEventAccess()
        }
        apply()
    }

    // MARK: - Deciding whether to capture

    private func apply() {
        let granted = CGPreflightListenEventAccess()
        let consented = settings.consentedAt != nil
        if granted, consented, !tap.isInstalled, !tap.install() {
            fail("macOS reports Input Monitoring as granted but refused to create the event tap. Quit and reopen Keystat.")
        }
        let paused = settings.isPaused()
        let resolution = settings.rules.resolve(bundleID: frontmostBundleID)
        var mode: Mode?
        if case .mode(let resolved) = resolution, tap.isInstalled, granted, !paused { mode = resolved }

        let burstWasOpen = engine.liveBurst != nil
        tap.setEnabled(mode != nil)
        engine.setMode(mode)
        // An excluded app in front leaves the working session open; a pause or a missing permission ends it.
        if paused || !granted { engine.resetSession() }
        engine.wordLogicPaused = SystemProbes.composingInputSource
        // Runs on every input-source change and every housekeeping pass.
        engine.layout = KeyboardProbe.currentLayout()
        if burstWasOpen, engine.liveBurst == nil { flush() }

        state.permissionGranted = granted
        state.tapRunning = tap.isEnabled
        state.modeID = mode?.id
        state.frontmostExcluded = resolution == .excluded
        state.paused = paused
        captureWanted = granted && consented && !paused && resolution != .excluded
        state.composingInputSource = engine.wordLogicPaused
        writeState()
        onChange?()
    }

    private func housekeeping() {
        // Settings can change without a notification reaching us; a timed pause can run out;
        // permission can be granted or revoked in System Settings.
        reloadSettings()
        if settings.paused, !settings.isPaused() {
            update { $0.resume() }
        }
        if Date().timeIntervalSince(lastFlush) >= Self.flushInterval { flush() }
        // Notifications can be switched off in System Settings at any time; look once a minute.
        if Self.wantsNotifications(settings), Date().timeIntervalSince(lastBreakStatusCheck) >= 60 {
            lastBreakStatusCheck = Date()
            breakNotifier.refresh()
        }
        // Take in what the editor extension wrote, if it is installed. Listing an empty folder is cheap.
        if settings.consentedAt != nil {
            do {
                let result = try SpoolIngester(store: store).ingest()
                if result.rejected > 0 { NSLog("Keystat: skipped %d invalid lines in the editor spool", result.rejected) }
            } catch {
                fail("Could not read the editor extension's records: \(error)")
            }
            refreshEditorExtension()
            folderSync.tick(storeURL: store.url) { [weak self] message in self?.fail(message) }
        }
        pollMicrophone()
        postWeeklyReportIfDue()
        // A keyboard plugged in or removed is noticed here, within one housekeeping interval.
        attachedKeyboards = KeyboardProbe.attachedKeyboards()
        if tap.eventsSeen >= 50, tap.eventsSynthetic == tap.eventsSeen {
            fail("Every key event so far looked program-generated and was dropped. Nothing is being measured; this is a bug in physical-key detection.")
        }
        // Catches up on a write held back by the once-a-minute limit, and on the day changing.
        writeWidgetSnapshot()
        apply()
    }

    // MARK: - Weekly report

    /// Posts the weekly report's notification the first time this runs on or after Monday 09:00 in
    /// a week not yet notified for. It waits until macOS allows notifications, so a week is not
    /// marked as done for a notification that could not be shown. A week with nothing typed in
    /// the one before it is marked as done without a notification.
    private func postWeeklyReportIfDue() {
        guard settings.weeklyReportNotification, breakNotifier.status == "on" else { return }
        do {
            guard let week = WeeklyReportNotice.weekDue(now: Date(), lastNotifiedWeek: try store.weeklyReportNotifiedWeek()) else { return }
            let report = try store.weeklyReport(settings: settings)
            try store.setWeeklyReportNotifiedWeek(week)
            if let body = WeeklyReportNotice.body(report) { breakNotifier.postWeeklyReport(body: body) }
        } catch {
            fail("Could not prepare the weekly report's notification: \(error)")
        }
    }

    // MARK: - Calls

    /// While any process records from the default microphone, typing is marked as during a call.
    /// Polled with housekeeping, so a call is noticed within one interval of starting or ending.
    private func pollMicrophone() {
        switch MicrophoneProbe.read() {
        case .inUse:
            engine.duringCall = true
            state.microphoneInUse = true
        case .idle:
            engine.duringCall = false
            state.microphoneInUse = false
        case .noInputDevice:
            engine.duringCall = false
            state.microphoneInUse = nil
        case .failed(let code):
            engine.duringCall = false
            state.microphoneInUse = nil
            fail("Could not ask macOS whether the microphone is in use (CoreAudio error \(code)). Typing is not being marked as during calls.")
        }
    }

    // MARK: - Secure input

    /// Reads who holds Secure Event Input and counts the time since the last poll as blind when
    /// capture would otherwise have been on at both ends of it.
    private func pollSecureInput() {
        let status = SecureInputProbe.read()
        blindTime.poll(
            now: ProcessInfo.processInfo.systemUptime, wall: Date(),
            // The lock screen holds secure input too, but nobody is working then: it is not blind time.
            blind: status.active && captureWanted && status.bundleID != "com.apple.loginwindow",
            holder: status.active ? status.holder : nil
        )
        guard status != secureInput else { return }
        secureInput = status
        state.secureInputActive = status.active
        state.secureInputHolder = status.active ? status.holder : nil
        writeState()
        onChange?()
    }

    // MARK: - Keys

    private func received(_ input: KeyInput) {
        // Only the time of the event is passed on; a reminder is due at most once per threshold.
        if let minutes = breaks.key(at: input.uptime) { breakNotifier.post(minutes: minutes) }
        // The fatigue detector gets the time and the kind of key, never the key itself. It always
        // runs; the setting decides whether its report becomes a notification.
        if fatigue.key(at: input.uptime, Self.fatigueKey(input)), settings.fatigueNudges {
            breakNotifier.postFatigue()
        }
        let wasIdle = engine.liveBurst == nil
        engine.handle(input)
        guard engine.liveBurst != nil else { return }
        idleTimer?.fireDate = Date(timeIntervalSinceNow: engine.gapThreshold + 0.05)
        if wasIdle { onBurstStarted?() }
    }

    /// A held key counts once, when it went down: its repeats are neither typing nor corrections.
    private static func fatigueKey(_ input: KeyInput) -> FatigueDetector.Key {
        guard !input.isRepeat else { return .other }
        switch KeyKind.classify(input) {
        case .character: return .character
        case .backspace: return .backspace
        case .navigation, .shortcut, .ignored: return .other
        }
    }

    private func finishBurst() {
        idleTimer?.fireDate = .distantFuture
        engine.endBurst()
        flush()
        onChange?()
    }

    private func flush() {
        lastFlush = Date()
        let blind = blindTime.drain()
        for (key, seconds) in blind {
            do {
                try store.addBlindTime(day: key.day, hour: key.hour, holder: key.holder, seconds: seconds)
            } catch {
                fail("Could not save blind time (\(Int(seconds.rounded())) s lost): \(error)")
            }
        }
        let deltas = engine.drain()
        guard !deltas.isEmpty else { return }
        do {
            try store.save(deltas)
        } catch {
            // The counts for this interval are gone. Say so instead of hiding it.
            fail("Could not save typing stats (\(deltas.hourly.count) buckets lost): \(error)")
        }
        refreshToday()
        widgets.markDirty()
        writeWidgetSnapshot()
    }

    private func writeWidgetSnapshot() {
        if let problem = widgets.writeIfDue(store: store, settings: settings) { fail(problem) }
    }

    private func refreshToday() {
        do {
            today = try store.totals(in: .today())
        } catch {
            fail("Could not read today's stats: \(error)")
        }
    }

    // MARK: - State and login item

    private func fail(_ message: String) {
        if state.lastError != message {
            NSLog("Keystat: %@", message)
        }
        state.lastError = message
    }

    private func writeState(force: Bool = false) {
        state.eventsSeen = tap.eventsSeen
        state.eventsSynthetic = tap.eventsSynthetic
        guard force || state != lastWrittenState else { return }
        state.updatedAt = Date()
        do {
            try store.saveAgentState(state)
            lastWrittenState = state
        } catch {
            NSLog("Keystat: could not write agent state: %@", String(describing: error))
        }
    }

    private func applyLoginItem() {
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundlePath.hasSuffix(".app") else {
            state.loginItemStatus = "unavailable: not running from the app bundle"
            return
        }
        let service = SMAppService.mainApp
        do {
            if settings.launchAtLogin, service.status != .enabled {
                try service.register()
            } else if !settings.launchAtLogin, service.status == .enabled {
                try service.unregister()
            }
        } catch {
            fail("Could not change the login item: \(error.localizedDescription)")
        }
        switch service.status {
        case .enabled: state.loginItemStatus = "enabled"
        case .notRegistered: state.loginItemStatus = "off"
        case .requiresApproval: state.loginItemStatus = "needs approval in System Settings → General → Login Items"
        // What macOS reports for an app that has never registered a login item.
        case .notFound: state.loginItemStatus = "off (never turned on)"
        @unknown default: state.loginItemStatus = "unknown"
        }
    }
}
