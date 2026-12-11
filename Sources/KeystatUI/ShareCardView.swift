import AppKit
import KeystatCore
import KeystatStore
import SwiftUI
import UniformTypeIdentifiers

/// The weekly card as an image for sharing. It draws from a `ShareCard`, which holds totals and
/// the split by mode only.
public struct ShareCardView: View {
    /// The card in points. Rendered at twice this, 1200 × 630 pixels, the usual size for a link preview.
    public static let size = CGSize(width: 600, height: 315)

    let card: ShareCard
    let dark: Bool

    public init(card: ShareCard, dark: Bool = false) {
        self.card = card
        self.dark = dark
    }

    // Fixed colours, not system ones: the image must look the same wherever it is rendered.
    private var background: Color { dark ? Color(red: 0.09, green: 0.10, blue: 0.13) : Color(red: 0.98, green: 0.97, blue: 0.95) }
    private var ink: Color { dark ? Color(red: 0.95, green: 0.95, blue: 0.96) : Color(red: 0.10, green: 0.11, blue: 0.14) }
    private var muted: Color { ink.opacity(0.58) }

    static func color(_ id: String) -> Color {
        id == ShareCard.customID ? .pink : ModeStyle.color(id)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Keystat").font(.system(size: 24, weight: .bold, design: .rounded)).foregroundStyle(ink)
                Spacer()
                Text("Week of \(card.week.from) to \(card.week.to)")
                    .font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(muted)
            }
            Spacer(minLength: 12)
            HStack(alignment: .top, spacing: 0) {
                figure("Active typing", Format.duration(card.activeSeconds), "")
                figure("Sentences", Format.wpm(card.sentenceNetWPM), "wpm")
                figure("Code", Format.linesPerMinute(card.codeLinesPerMinute), "lines/min")
                figure("Accuracy", Format.percent(card.accuracy), "")
            }
            Spacer(minLength: 12)
            modeBar
            Spacer(minLength: 10)
            Text("Measured from real work, not typing tests. Counts and timings only.")
                .font(.system(size: 11)).foregroundStyle(muted)
        }
        .padding(28)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(background)
    }

    private func figure(_ label: String, _ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased()).font(.system(size: 10, weight: .semibold)).kerning(0.6).foregroundStyle(muted)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(ink)
                    .lineLimit(1).minimumScaleFactor(0.6)
                if !unit.isEmpty { Text(unit).font(.system(size: 11)).foregroundStyle(muted).lineLimit(1) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var modeBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geometry in
                HStack(spacing: 2) {
                    ForEach(card.modes, id: \.id) { mode in
                        Rectangle().fill(Self.color(mode.id))
                            .frame(width: max(2, (geometry.size.width - CGFloat(max(0, card.modes.count - 1)) * 2) * card.fraction(mode)))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            .frame(height: 10)
            HStack(spacing: 12) {
                ForEach(card.modes.prefix(6), id: \.id) { mode in
                    HStack(spacing: 4) {
                        Circle().fill(Self.color(mode.id)).frame(width: 7, height: 7)
                        Text("\(mode.name) \(Int((card.fraction(mode) * 100).rounded()))%")
                            .font(.system(size: 11)).foregroundStyle(muted).lineLimit(1).fixedSize()
                    }
                }
            }
        }
    }

    /// The card as PNG data, 1200 × 630 pixels.
    @MainActor
    public static func png(card: ShareCard, dark: Bool = false) throws -> Data {
        let renderer = ImageRenderer(content: ShareCardView(card: card, dark: dark))
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }
}

/// "Save weekly card…": asks where, then writes the card as a PNG.
struct ShareCardButton: View {
    let card: ShareCard
    @Environment(\.colorScheme) private var colorScheme
    @State private var failure: String?

    var body: some View {
        HStack(spacing: 10) {
            Button {
                save()
            } label: {
                Label("Save weekly card…", systemImage: "square.and.arrow.down")
            }
            .disabled(!card.hasData)
            .help("An image of the week's totals for sharing. No keys, letter pairs, app names or hours.")
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
            }
        }
    }

    @MainActor private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "keystat-week.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ShareCardView.png(card: card, dark: colorScheme == .dark).write(to: url, options: .atomic)
            failure = nil
        } catch {
            failure = "Could not save the card: \(error.localizedDescription)"
        }
    }
}
