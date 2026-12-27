import SwiftUI
import WidgetKit

private struct InboxEntry: TimelineEntry {
    let date: Date
    let status: ComplicationStatus?

    static var example: Self {
        let now = Date()
        return Self(date: now, status: .init(needsYou: 2, working: 1, updatedAt: now))
    }

    static func current() -> Self {
        let now = Date()
        let status = ComplicationCache.read()
        return Self(date: now, status: status?.isFresh(at: now) == true ? status : nil)
    }
}

private struct InboxProvider: TimelineProvider {
    func placeholder(in context: Context) -> InboxEntry { .example }

    func getSnapshot(in context: Context, completion: @escaping (InboxEntry) -> Void) {
        completion(context.isPreview ? .example : .current())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<InboxEntry>) -> Void) {
        let entry = InboxEntry.current()
        var entries = [entry]
        // Schedule the launcher in advance so expiry doesn't depend on another app launch.
        if let status = entry.status {
            entries.append(InboxEntry(date: status.expiresAt, status: nil))
        }
        completion(Timeline(entries: entries, policy: .never))
    }
}

@main
struct WristThreadsComplications: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: ComplicationStatus.kind, provider: InboxProvider()) { entry in
            InboxComplication(status: entry.status)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("WristThreads")
        .description("Open your inbox and see recent counts across all machines.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
    }
}

private struct InboxComplication: View {
    @Environment(\.widgetFamily) private var family
    let status: ComplicationStatus?

    private var needsYou: Int { status?.needsYou ?? 0 }
    private var working: Int { status?.working ?? 0 }
    private var count: Int { needsYou > 0 ? needsYou : working }
    private var symbol: String {
        if needsYou > 0 { return "exclamationmark.bubble.fill" }
        if working > 0 { return "circle.dashed" }
        return "list.bullet"
    }

    private var summary: String {
        if needsYou > 0 { return needsYou == 1 ? "1 needs you" : "\(needsYou) need you" }
        if working > 0 { return "\(working) working" }
        return "WristThreads"
    }

    private var accessibilitySummary: String {
        count > 0 ? "WristThreads, \(summary)" : "WristThreads"
    }

    var body: some View {
        switch family {
        case .accessoryInline:
            Label(summary, systemImage: symbol)
                .accessibilityLabel(accessibilitySummary)
                .privacySensitive(count > 0)
        case .accessoryCorner:
            Image(systemName: symbol)
                .font(.title2.bold())
                .widgetAccentable()
                .widgetLabel { Text(summary) }
                .accessibilityLabel(accessibilitySummary)
                .privacySensitive(count > 0)
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                if count > 0 {
                    VStack(spacing: 0) {
                        Image(systemName: symbol)
                            .font(.caption2.bold())
                            .foregroundStyle(needsYou > 0 ? .orange : .cyan)
                            .widgetAccentable()
                        Text(count > 99 ? "99+" : String(count))
                            .font(.system(.headline, design: .rounded, weight: .bold))
                            .minimumScaleFactor(0.65)
                    }
                    .padding(3)
                } else {
                    ThreadMark()
                        .padding(9)
                }
            }
            .widgetLabel { Text(summary) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilitySummary)
            .privacySensitive(count > 0)
        case .accessoryRectangular:
            rectangular
        default:
            ThreadMark()
        }
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                ThreadMark().frame(width: 14, height: 12)
                Text("WristThreads").fontWeight(.semibold)
                Spacer(minLength: 2)
                if let status {
                    Text(status.updatedAt, style: .time)
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption2)
            if let status {
                row("Needs you", "exclamationmark.bubble.fill", .orange, status.needsYou)
                row("Working", "circle.dashed", .cyan, status.working)
            } else {
                Label("Open inbox", systemImage: "arrow.up.right")
                    .font(.headline)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }

    private func row(_ title: String, _ symbol: String, _ color: Color, _ count: Int) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .frame(width: 16)
                .foregroundStyle(color)
                .widgetAccentable()
            Text(title)
            Spacer(minLength: 4)
            Text("\(count)")
                .fontWeight(.bold)
                .monospacedDigit()
                .privacySensitive()
        }
        .font(.footnote)
    }
}

/// A simplified version of the three rows in the app icon, also legible in a single tint.
private struct ThreadMark: View {
    var body: some View {
        VStack(spacing: 2) {
            ForEach([Color.orange, .mint, .cyan], id: \.self) { color in
                HStack(spacing: 2) {
                    Circle().foregroundStyle(color).widgetAccentable()
                    Capsule().frame(maxWidth: .infinity)
                }
            }
        }
        .aspectRatio(1.2, contentMode: .fit)
    }
}
