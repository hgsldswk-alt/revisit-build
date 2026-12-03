import Foundation

enum Fixtures {
    static func install(in state: inout Library, demoAttachment: String?, at now: Date = .now) {
        guard state.items.isEmpty else { return }
        let calendar = Calendar.current
        func ago(_ days: Int) -> Date { calendar.date(byAdding: .day, value: -days, to: now) ?? now }
        let groups: [(BuiltIn, Int)] = [
            (.recipe, 8), (.article, 12), (.video, 6), (.shopping, 4), (.place, 3), (.idea, 3), (.other, 1)
        ]
        var items: [Item] = []
        for (group, amount) in groups {
            for index in 0..<amount {
                let domain = group.rawValue + ".example"
                guard let url = URL(string: "https://" + domain + "/" + String(index + 1)) else { continue }
                var item = Item.link(url, title: L.f("demo.generic", group.title, index + 1), date: ago(index + 2))
                item.group = group.rawValue
                item.manualGroup = true
                switch (group, index) {
                case (.recipe, 0):
                    item = Item.link(URL(string: "https://kitchen.example/recipe")!, title: L.t("demo.recipe"), date: ago(64))
                case (.article, 0):
                    item = Item.link(URL(string: "https://fieldnotes.example/walk")!, title: L.t("demo.article"),
                                     text: L.t("demo.excerpt"), date: ago(47))
                case (.video, 0):
                    item = Item.link(URL(string: "https://papertrail.example/video")!, title: L.t("demo.video"), date: ago(22))
                case (.place, 0):
                    item.title = L.t("demo.place")
                    item.savedAt = now.addingTimeInterval(-3600)
                case (.idea, 0):
                    if let demoAttachment {
                        item = Item(kind: .image, title: L.t("demo.idea"), attachment: demoAttachment, savedAt: ago(1))
                    } else {
                        item = Item(kind: .text, title: L.t("demo.idea"), text: L.t("demo.idea"), savedAt: ago(1))
                    }
                case (.shopping, 0):
                    item = Item(kind: .text, title: L.t("demo.shopping"), text: L.t("demo.shopping"), savedAt: ago(1).addingTimeInterval(-60))
                default: break
                }
                item.group = group.rawValue
                item.manualGroup = true
                items.append(item)
            }
        }
        state.merge(items)
        state.prepare(at: now)
        guard Launch.demo, let first = state.queue?.remaining.first, let yesterday = calendar.date(byAdding: .day, value: -1, to: now) else { return }
        _ = try? state.process(first, .done, at: now)
        for offset in 0..<5 {
            let date = calendar.date(byAdding: .day, value: -offset, to: yesterday) ?? yesterday
            state.events.append(ReviewEvent(item: UUID(), day: Library.day(date), at: date, age: 14))
        }
    }
}
