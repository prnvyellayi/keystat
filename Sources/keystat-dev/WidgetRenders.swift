import AppKit
import KeystatCore
import KeystatStore
import KeystatWidgetViews
import SwiftUI

/// A widget the way the desktop shows it: its own size, the system's margin and rounded card.
private struct WidgetCard: View {
    let snapshot: WidgetSnapshot?
    let size: WidgetSize
    var caption: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            KeystatWidgetView(snapshot: snapshot, size: size)
                .padding(16)
                .frame(width: size.points.width, height: size.points.height)
                .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
            if let caption {
                Text(caption).font(.system(size: 10)).foregroundStyle(.white.opacity(0.9))
            }
        }
    }
}

private struct Backdrop<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(LinearGradient(colors: [Color(red: 0.25, green: 0.38, blue: 0.55), Color(red: 0.45, green: 0.33, blue: 0.5)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}

/// Draws the three widget sizes from the database's snapshot, light and dark, plus the states a
/// real day does not show: no goal, a goal in words, a day of only code, nothing typed, no file.
func renderWidgets(store: Store, output: URL) throws {
    let now = Date()
    let snapshot = try store.widgetSnapshot(settings: try store.loadSettings(), now: now)
    // The file format is part of what the widgets depend on, so the renders go through it.
    let file = output.deletingLastPathComponent().appendingPathComponent(WidgetSnapshot.fileName)
    try WidgetSnapshotFile.write(snapshot, to: file)
    guard let read = WidgetSnapshotFile.read(from: file) else { throw CocoaError(.fileReadCorruptFile) }
    print("wrote \(file.path)")

    for dark in [false, true] {
        try render(Backdrop {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 20) {
                    WidgetCard(snapshot: read, size: .small)
                    WidgetCard(snapshot: read, size: .medium)
                }
                WidgetCard(snapshot: read, size: .large)
            }
        }, size: NSSize(width: 788, height: 422), dark: dark, to: output.appendingPathComponent(dark ? "widgets-dark.png" : "widgets.png"))
    }

    var noGoal = read
    noGoal.goal = nil
    var words = read
    words.goal = WidgetSnapshot.Goal(kind: .words, target: 1500, progress: 1720, streak: 3)
    var codeOnly = read
    codeOnly.sentenceWPM = nil
    codeOnly.modes = read.modes.filter { $0.rule == .token }
    let tomorrow = DayClock().day(now.addingTimeInterval(86_400))
    let nextDay = read.shown(on: tomorrow)
    let never = WidgetSnapshot(generatedAt: now, day: DayClock().day(now))
    try render(Backdrop {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                WidgetCard(snapshot: noGoal, size: .small, caption: "no goal")
                WidgetCard(snapshot: words, size: .small, caption: "goal in words, met")
                WidgetCard(snapshot: codeOnly, size: .small, caption: "only code today")
                WidgetCard(snapshot: nextDay, size: .small, caption: "nothing typed yet today")
                WidgetCard(snapshot: nil, size: .small, caption: "no snapshot file")
            }
            HStack(alignment: .top, spacing: 14) {
                WidgetCard(snapshot: nextDay, size: .medium, caption: "nothing typed yet today")
                WidgetCard(snapshot: nil, size: .medium, caption: "no snapshot file")
            }
            HStack(alignment: .top, spacing: 14) {
                WidgetCard(snapshot: never, size: .large, caption: "nothing ever recorded")
                WidgetCard(snapshot: nil, size: .large, caption: "no snapshot file")
            }
        }
    }, size: NSSize(width: 946, height: 868), to: output.appendingPathComponent("widgets-states.png"))
}
