import Foundation
import KeystatCore
import KeystatWidgetViews
import SwiftUI
import WidgetKit

// The widget extension. It runs sandboxed, cannot open the database and never sees a key press:
// all it does is read the snapshot file the agent writes and draw it.

/// Where the agent leaves the snapshot, and reading it from inside the sandbox.
enum SnapshotSource {
    static var url: URL {
        // In the sandbox the home folder reads as the extension's own container; the snapshot is in
        // the person's real one, which the user database still names.
        let home = getpwuid(getuid()).flatMap { $0.pointee.pw_dir }.map { String(cString: $0) } ?? NSHomeDirectory()
        // The build script records the path it granted read access to; they must be the same path.
        let relative = Bundle.main.object(forInfoDictionaryKey: "KeystatWidgetSnapshotPath") as? String
        return URL(fileURLWithPath: home).appendingPathComponent(relative ?? WidgetSnapshot.defaultHomeRelativePath)
    }

    static func read() -> WidgetSnapshot? {
        (try? Data(contentsOf: url)).flatMap(WidgetSnapshot.decode)
    }

    /// One line in the system log per launch saying whether the snapshot could be read, so a blank
    /// widget can be told apart from a blocked one.
    static func logAccess() {
        do {
            let data = try Data(contentsOf: url)
            if let snapshot = WidgetSnapshot.decode(data) {
                NSLog("Keystat widgets: read the snapshot for %@, written %d s ago (%d bytes)",
                      snapshot.day, Int(Date().timeIntervalSince(snapshot.generatedAt)), data.count)
            } else {
                NSLog("Keystat widgets: %@ is not a snapshot this version understands (%d bytes)", url.path, data.count)
            }
        } catch {
            NSLog("Keystat widgets: could not read %@: %@", url.path, String(describing: error))
        }
    }
}

struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

struct SnapshotProvider: TimelineProvider {
    private static func entry(at date: Date, from snapshot: WidgetSnapshot?) -> SnapshotEntry {
        SnapshotEntry(date: date, snapshot: snapshot?.shown(on: DayClock().day(date)))
    }

    /// The layout with no numbers in it; WidgetKit shows it blurred while the real one loads.
    func placeholder(in context: Context) -> SnapshotEntry {
        let now = Date()
        return SnapshotEntry(date: now, snapshot: WidgetSnapshot(generatedAt: now, day: DayClock().day(now)))
    }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        completion(Self.entry(at: Date(), from: SnapshotSource.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let now = Date()
        let snapshot = SnapshotSource.read()
        var entries = [Self.entry(at: now, from: snapshot)]
        // At midnight today's figures are yesterday's, whether or not the agent is running to say so.
        let calendar = Calendar.current
        if let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) {
            entries.append(Self.entry(at: midnight, from: snapshot))
        }
        // The agent asks for a reload whenever it writes. This is the fallback for a request that
        // never arrives: look at the file again in a quarter of an hour.
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(15 * 60))))
    }
}

struct KeystatWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry

    var body: some View {
        KeystatWidgetView(snapshot: entry.snapshot, size: size)
            .containerBackground(.background, for: .widget)
    }

    private var size: WidgetSize {
        switch family {
        case .systemSmall: return .small
        case .systemLarge, .systemExtraLarge: return .large
        default: return .medium
        }
    }
}

struct KeystatWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "app.keystat.typing", provider: SnapshotProvider()) { entry in
            KeystatWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Keystat")
        .description("Small: today's speed, accuracy and typing time. Medium: your hours and modes today. Large: when you type and the keys that slip most.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct KeystatWidgetBundle: WidgetBundle {
    init() { SnapshotSource.logAccess() }

    var body: some Widget {
        KeystatWidget()
    }
}
