import Foundation

struct WidgetRow: Codable, Equatable, Identifiable {
    var id: UUID
    var group: String?
    var title: String?
    var saved: Date
    var laterUntil: Date?
    var sourceHash: String
}

struct WidgetDay: Equatable {
    var date: Date
    var day: String
    var pro: Bool
    var total: Int
    var processed: Int
    var rows: [WidgetRow]
}

struct WidgetData: Codable, Equatable {
    var pro: Bool
    var quota: Int
    var queue: DailyQueue?
    var rows: [WidgetRow]

    init(_ state: Library) {
        pro = state.preferences.pro
        guard pro else { quota = 3; queue = nil; rows = []; return }
        quota = state.limit
        queue = state.queue
        let snapshotIDs = Set(state.queue?.ids ?? [])
        rows = state.items.filter { $0.isPending || snapshotIDs.contains($0.id) }.map { item in
            let privacy = state.preferences.widgetPrivacy
            return WidgetRow(id: item.id,
                             group: privacy == .hidden ? nil : state.group(item),
                             title: privacy == .title ? item.displayTitle : nil,
                             saved: item.savedAt,
                             laterUntil: item.isPending ? item.laterUntil : .distantFuture,
                             sourceHash: Item.digest(Data(item.sourceKey.utf8)))
        }
    }

    func entry(at date: Date) -> WidgetDay {
        let day = Library.day(date)
        let table = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        if let queue, queue.day == day, !queue.ids.isEmpty {
            return WidgetDay(date: date, day: day, pro: pro, total: queue.ids.count, processed: queue.decisions.count,
                             rows: queue.ids.prefix(3).compactMap { table[$0] })
        }
        let ids = QueueOrder.choose(rows, count: queue?.day == day ? (queue?.limit ?? quota) : quota,
                                    date: { $0.saved }, source: { $0.sourceHash }, id: { $0.id },
                                    eligible: { $0.laterUntil.map { $0 <= date } ?? true })
        return WidgetDay(date: date, day: day, pro: pro, total: ids.count, processed: 0,
                         rows: ids.prefix(3).compactMap { table[$0] })
    }
}

enum QueueOrder {
    static func choose<Element>(_ items: [Element], count: Int, date: (Element) -> Date,
                                source: (Element) -> String, id: (Element) -> UUID,
                                eligible: (Element) -> Bool) -> [UUID] {
        var pool = items.filter(eligible).sorted {
            if date($0) == date($1) { return id($0).uuidString < id($1).uuidString }
            return date($0) < date($1)
        }
        var result: [UUID] = []
        var last: String?
        let target = min(count, pool.count)
        var counts: [String: Int] = [:]
        for candidate in pool { counts[source(candidate), default: 0] += 1 }
        while result.count < target {
            let remaining = target - result.count - 1
            let cap = (remaining + 1) / 2
            let capacity = counts.values.reduce(0) { $0 + min($1, cap) }

            let index = pool.firstIndex { candidate in
                let key = source(candidate)
                guard key != last, let available = counts[key] else { return false }
                let withoutCurrent = capacity - min(available, cap) + min(available - 1, remaining / 2)
                return withoutCurrent >= remaining
            } ?? pool.firstIndex { source($0) != last } ?? 0
            let selected = pool.remove(at: index)
            result.append(id(selected))
            let key = source(selected)
            counts[key, default: 0] -= 1
            last = key
        }
        return result
    }
}
