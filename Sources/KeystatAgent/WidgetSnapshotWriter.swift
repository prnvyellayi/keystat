import Foundation
import KeystatCore
import KeystatStore
import WidgetKit

/// Keeps the file the desktop widgets read up to date, and tells WidgetKit when it changed.
///
/// Main thread only.
final class WidgetSnapshotWriter {
    private var schedule = WidgetSnapshotSchedule()
    private var askedForConfigurations = false

    /// Something the widgets show has changed.
    func markDirty() { schedule.markDirty() }

    /// Writes the snapshot if one is due. Returns what went wrong, or nil.
    func writeIfDue(store: Store, settings: UserSettings, now: Date = Date()) -> String? {
        let day = DayClock().day(now)
        guard schedule.isDue(now: now, day: day) else { return nil }
        do {
            try WidgetSnapshotFile.write(try store.widgetSnapshot(settings: settings, now: now))
            schedule.attempted(now: now, day: day, succeeded: true)
        } catch {
            schedule.attempted(now: now, day: day, succeeded: false)
            return "Could not write the widget snapshot (\(WidgetSnapshotFile.defaultURL.path)); the desktop widgets show old numbers: \(error)"
        }
        // WidgetKit gives no answer to this; a widget that is not on the desktop is simply not redrawn.
        WidgetCenter.shared.reloadAllTimelines()
        logConfigurationsOnce()
        return nil
    }

    /// Once per launch, records whether WidgetKit knows this app's widgets, for troubleshooting.
    private func logConfigurationsOnce() {
        guard !askedForConfigurations else { return }
        askedForConfigurations = true
        WidgetCenter.shared.getCurrentConfigurations { result in
            switch result {
            case .success(let widgets):
                NSLog("Keystat: WidgetKit reports %d of this app's widgets in use", widgets.count)
            case .failure(let error):
                NSLog("Keystat: WidgetKit could not list this app's widgets: %@", String(describing: error))
            }
        }
    }
}
