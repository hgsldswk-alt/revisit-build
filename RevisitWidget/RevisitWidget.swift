import SwiftUI
import WidgetKit

extension WidgetDay: TimelineEntry {}

private struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> WidgetDay { sample() }

    func getSnapshot(in context: Context, completion: @escaping (WidgetDay) -> Void) {
        if context.isPreview { completion(sample()); return }
        let data = (try? Repository.shared().readForWidget()) ?? WidgetData(Library())
        completion(data.entry(at: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WidgetDay>) -> Void) {
        let data = (try? Repository.shared().readForWidget()) ?? WidgetData(Library())
        let calendar = Calendar.current
        let now = Date()
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(3600)
        completion(Timeline(entries: [data.entry(at: now), data.entry(at: tomorrow)], policy: .after(tomorrow)))
    }

    private func sample() -> WidgetDay {
        var library = Library()
        library.preferences.pro = true
        let items = (0..<3).map { _ in Item(kind: .text, title: "", text: UUID().uuidString) }
        library.merge(items)
        library.prepare(at: .now)
        return WidgetData(library).entry(at: .now)
    }
}

private struct WidgetFace: View {
    let entry: WidgetDay
    private let ink = Color(red: 38/255, green: 70/255, blue: 83/255)
    private let paper = Color(red: 251/255, green: 247/255, blue: 242/255)
    private let apricot = Color(red: 244/255, green: 162/255, blue: 97/255)

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(L.t("tab.today"), systemImage: "sun.max").font(.headline)
                Spacer()
                if entry.pro && entry.total > 0 {
                    Text("\(entry.processed) / \(entry.total)").font(.system(.callout, design: .rounded).bold())
                        .padding(.horizontal, 8).padding(.vertical, 3).background(apricot.opacity(0.32), in: Capsule())
                }
            }
            if !entry.pro {
                Text(L.t("widget.locked")).font(.subheadline)
            } else if entry.day != Library.day(.now) {
                Text(L.t("widget.stale")).font(.subheadline)
            } else if entry.rows.isEmpty {
                Text(L.t("today.empty")).font(.subheadline)
            } else {
                ForEach(Array(entry.rows.enumerated()), id: \.element.id) { index, row in
                    Link(destination: URL(string: "revisit://today/" + row.id.uuidString)!) {
                        Label(row.title ?? row.group.map { BuiltIn(rawValue: $0)?.title ?? $0 } ?? L.f("widget.item", index + 1),
                              systemImage: row.group.flatMap { BuiltIn(rawValue: $0)?.icon } ?? "bookmark")
                            .font(.caption).lineLimit(1).privacySensitive(row.title != nil || row.group != nil)
                    }.accessibilityIdentifier("widget.item." + String(index + 1))
                }
                if entry.total > entry.rows.count {
                    Text(L.f("widget.extra", entry.total - entry.rows.count)).font(.caption2)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(ink).tint(ink)
        .containerBackground(paper, for: .widget)
        .widgetURL(URL(string: entry.pro ? "revisit://today" : "revisit://premium"))
    }
}

@main
struct RevisitWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Repository.widgetKind, provider: Provider()) { entry in WidgetFace(entry: entry) }
            .configurationDisplayName(L.t("widget.title"))
            .description(L.t("widget.instructions"))
            .supportedFamilies([.systemMedium])
    }
}
