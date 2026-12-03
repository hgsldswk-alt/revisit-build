import Foundation
import CryptoKit

enum L {
    static func t(_ key: String) -> String {
        let table = key.hasPrefix("core.") ? "CoreFeatures" : nil
        return NSLocalizedString(key, tableName: table, comment: "")
    }
    static func f(_ key: String, _ args: CVarArg...) -> String {
        String(format: t(key), locale: .current, arguments: args)
    }
}

enum RevisitError: String, Error {
    case container, storage, unsupported, invalidImage, invalidFile, tooLarge, invalidCode, empty, stale
    var message: String { L.t("error." + rawValue) }
}

enum BuiltIn: String, Codable, CaseIterable, Identifiable {
    case recipe, article, video, shopping, place, idea, other
    var id: String { rawValue }
    var title: String { L.t("group." + rawValue) }
    var icon: String {
        switch self {
        case .recipe: "fork.knife"
        case .article: "newspaper"
        case .video: "play.fill"
        case .shopping: "bag"
        case .place: "mappin"
        case .idea: "lightbulb"
        case .other: "tray"
        }
    }
}

enum SaveKind: String, Codable { case link, image, text, video, file }
enum ReviewAction: String, Codable, CaseIterable { case done, archive, later }
enum Milestone: String, Codable, CaseIterable { case streak, century }
enum WidgetPrivacy: String, Codable, CaseIterable { case hidden, group, title }
enum PremiumFeature: String, Codable, CaseIterable {
    case bookmarks, reddit, search, backupExport, backupRestore, customGroup

    func allowed(pro: Bool, used: Set<Self>) -> Bool { pro || !used.contains(self) }

    func record(pro: Bool, succeeded: Bool, used: inout Set<Self>) {
        if !pro && succeeded { used.insert(self) }
    }
}

struct Item: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: SaveKind
    var title: String
    var text = ""
    var note: String?
    var url: String?
    var attachment: String?
    var savedAt = Date()
    var importedWithoutDate: Bool?
    var group: String?
    var manualGroup: Bool?
    var action: ReviewAction?
    var laterUntil: Date?
    var actionAt: Date?
    var tags: [String]?
    var pinnedAt: Date?
    var trashedAt: Date?
    var reminder: ItemReminder?
    var recipe: SavedRecipe?
    var place: SavedPlace?
    var file: SavedFile?
    var titleIsInferred: Bool?

    var sourceURL: URL? { url.flatMap(Self.webURL) }
    var source: String { sourceURL?.host?.lowercased() ?? L.t(kind == .file ? "core.kind.file" : "kind." + kind.rawValue) }
    var sourceKey: String { sourceURL?.host?.lowercased().replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression) ?? kind.rawValue }
    var key: String {
        if let sourceURL {
            guard var parts = URLComponents(url: sourceURL, resolvingAgainstBaseURL: false) else {
                return "url:" + sourceURL.absoluteString
            }
            let scheme = parts.scheme?.lowercased()
            let host = parts.host?.lowercased()
            parts.scheme = scheme
            parts.host = host
            parts.fragment = nil
            if parts.path == "/" { parts.path = "" }
            if (scheme == "https" && parts.port == 443) || (scheme == "http" && parts.port == 80) { parts.port = nil }
            return "url:" + (parts.string ?? sourceURL.absoluteString)
        }
        if let attachment { return "image:" + attachment }
        if let file { return "file:" + file.path }
        return "text:" + Self.digest(Data(text.trimmingCharacters(in: .whitespacesAndNewlines).utf8))
    }

    var displayTitle: String { title.isEmpty ? (file?.name ?? L.t("kind." + kind.rawValue)) : title }
    var isPending: Bool { trashedAt == nil && (action == nil || action == .later) }
    func eligible(on date: Date) -> Bool { isPending && (laterUntil.map { $0 <= date } ?? true) }
    var valid: Bool {
        guard title.utf8.count <= 8_192, text.utf8.count <= 512_000,
              (note?.utf8.count ?? 0) <= 100_000,
              (url?.utf8.count ?? 0) <= 16_384, savedAt.timeIntervalSince1970.isFinite,
              group.map({ BuiltIn(rawValue: $0) != nil || RuleCode.nameValid($0) }) ?? true,
              tags.map({ $0 == CollectionActions.tags($0) }) ?? true,
              reminder.map(\.valid) ?? true,
              recipe.map(\.valid) ?? true, place.map(\.valid) ?? true else { return false }
        if kind == .file { return attachment == nil && url == nil && file?.valid == true }
        guard file == nil else { return false }
        if kind == .image { return attachment.map(Self.validAttachment) == true && url == nil }
        guard attachment == nil else { return false }
        if kind == .text { return url == nil && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return sourceURL != nil
    }

    static func validAttachment(_ name: String) -> Bool {
        name.range(of: "^Attachments/[a-f0-9]{64}\\.jpg$", options: .regularExpression) != nil
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func webURL(_ value: String) -> URL? {
        guard let parts = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil else { return nil }
        return parts.url
    }

    static func link(_ url: URL, title: String = "", text: String = "", date: Date = .now) -> Self {
        let guess = Grouping.guess(host: url.host ?? "", text: url.path + " " + title + " " + text, kind: .link)
        return Item(kind: guess == .video ? .video : .link,
                    title: title.isEmpty ? (url.host ?? "") : title, text: text, url: url.absoluteString,
                    savedAt: date, titleIsInferred: title.isEmpty ? true : nil)
    }
}

struct GroupRule: Codable, Equatable, Hashable {
    var group: String
    var domain: String
}

enum Grouping {
    static func guess(host: String, text: String, kind: SaveKind) -> BuiltIn {
        let host = host.lowercased()
        let words = text.lowercased()
        func matches(_ needles: [String]) -> Bool {
            needles.contains { host.contains($0) || words.contains($0) }
        }
        if matches(["recipe", "allrecipes", "cookpad", "菜谱", "食譜", "レシピ", "烘焙"]) { return .recipe }
        if kind == .video || matches(["youtube", "youtu.be", "vimeo", "tiktok", "bilibili", "video", "视频", "影片", "動画", "/watch", "/reel", "/shorts"]) { return .video }
        if matches(["amazon.", "etsy", "shopping", "/product", "/shop", "购物", "購物", "商品", "買い物"]) { return .shopping }
        if matches(["maps.", "maps/", "map-pin", "location", "地点", "地點", "地図", "場所"]) { return .place }
        if matches(["article", "blog", "fieldnotes", "newspaper", "文章", "記事", "/read", "/post"]) { return .article }
        if kind == .text || matches(["idea", "想法", "アイデア"]) { return .idea }
        return .other
    }

    static func resolve(_ item: Item, rules: [GroupRule]) -> String {
        if item.manualGroup == true, let group = item.group { return group }
        let host = item.sourceURL?.host?.lowercased() ?? ""
        if let match = rules.filter({ host == $0.domain || host.hasSuffix("." + $0.domain) })
            .max(by: { $0.domain.count < $1.domain.count }) { return match.group }
        if item.recipe != nil { return BuiltIn.recipe.rawValue }
        if item.place != nil { return BuiltIn.place.rawValue }
        return guess(host: host, text: (item.sourceURL?.path ?? "") + " " + item.title + " " + item.text, kind: item.kind).rawValue
    }
}

struct DailyQueue: Codable, Equatable {
    var day: String
    var limit: Int
    var ids: [UUID]
    var decisions: [UUID: ReviewAction] = [:]
    var remaining: [UUID] { ids.filter { decisions[$0] == nil } }
}

struct ReviewEvent: Codable, Equatable, Identifiable {
    var id = UUID()
    var item: UUID
    var day: String
    var at: Date
    var age: Int
}

struct Preferences: Codable, Equatable {
    var dailyLimit = 3
    var reminder = false
    var hour = 8
    var minute = 0
    var widgetPrivacy = WidgetPrivacy.hidden
    var pro = false
    var used: Set<PremiumFeature> = []
    var seenPaywall = false
    var reviewVersions: Set<String> = []
}

struct ReviewUndo {
    var item: UUID
    var action: ReviewAction?
    var laterUntil: Date?
    var actionAt: Date?
    var queueDay: String
    var decision: ReviewAction?
    var event: UUID?
    var expires: Date
}

struct Library: Codable, Equatable {
    var items: [Item] = []
    var queue: DailyQueue?
    var preferences = Preferences()
    var groups: [String] = []
    var rules: [GroupRule] = []
    var events: [ReviewEvent] = []
    var milestones: Set<Milestone> = []
    var shownMilestones: Set<Milestone> = []

    var limit: Int { preferences.pro ? min(10, max(1, preferences.dailyLimit)) : 3 }

    func item(_ id: UUID) -> Item? { items.first { $0.id == id && $0.trashedAt == nil } }

    static func day(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.era, .year, .month, .day], from: date)
        return [parts.era, parts.year, parts.month, parts.day].map { String($0 ?? 0) }.joined(separator: "-")
    }

    static func age(_ date: Date, at now: Date, calendar: Calendar = .current) -> Int {
        max(0, calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0)
    }

    static func choose(_ items: [Item], count: Int, at now: Date) -> [UUID] {
        QueueOrder.choose(items, count: count, date: { $0.savedAt }, source: { $0.sourceKey },
                          id: { $0.id }, eligible: { $0.eligible(on: now) })
    }

    mutating func prepare(at now: Date, calendar: Calendar = .current) {
        let day = Self.day(now, calendar: calendar)
        if let queue, queue.day == day, !queue.ids.isEmpty { return }
        let quota = queue?.day == day ? (queue?.limit ?? limit) : limit
        queue = DailyQueue(day: day, limit: quota, ids: Self.choose(items, count: quota, at: now))
    }

    func group(_ item: Item) -> String { item.group ?? BuiltIn.other.rawValue }

    @discardableResult mutating func merge(_ incoming: [Item], updatingContent: Bool = false) -> Int {
        var keys = Dictionary(items.indices.map { (items[$0].key, $0) }, uniquingKeysWith: { first, _ in first })
        var ids = Set(items.map(\.id))
        var count = 0
        for var item in incoming where item.valid {
            if let existing = keys[item.key] {
                if updatingContent, items[existing].trashedAt == nil {
                    LocalContent.enrich(&items[existing], from: item)
                    items[existing].group = Grouping.resolve(items[existing],
                        rules: preferences.pro ? rules : rules.filter { BuiltIn(rawValue: $0.group) != nil })
                }
                continue
            }
            if !ids.insert(item.id).inserted { item.id = UUID(); ids.insert(item.id) }
            if item.manualGroup != true {
                item.group = Grouping.resolve(item, rules: preferences.pro ? rules : rules.filter { BuiltIn(rawValue: $0.group) != nil })
            }
            keys[item.key] = items.count
            items.append(item)
            count += 1
        }
        return count
    }

    mutating func process(_ id: UUID, _ action: ReviewAction, at now: Date, calendar: Calendar = .current) throws -> ReviewUndo {
        guard let index = items.firstIndex(where: { $0.id == id }),
              items[index].eligible(on: now),
              let queue, queue.remaining.contains(id) else { throw RevisitError.stale }
        let previous = items[index]
        var undo = ReviewUndo(item: id, action: previous.action, laterUntil: previous.laterUntil,
                              actionAt: previous.actionAt, queueDay: queue.day,
                              decision: queue.decisions[id], event: nil, expires: now.addingTimeInterval(5))
        items[index].action = action
        items[index].actionAt = now
        items[index].laterUntil = action == .later ? calendar.date(byAdding: .day, value: 3, to: calendar.startOfDay(for: now)) : nil
        self.queue?.decisions[id] = action
        if action != .later {
            let event = ReviewEvent(item: id, day: Self.day(now, calendar: calendar), at: now,
                                    age: Self.age(previous.savedAt, at: now, calendar: calendar))
            events.append(event)
            undo.event = event.id
        }
        return undo
    }

    mutating func undo(_ undo: ReviewUndo, at now: Date) throws {
        guard now < undo.expires, let index = items.firstIndex(where: { $0.id == undo.item }) else { throw RevisitError.stale }
        items[index].action = undo.action
        items[index].laterUntil = undo.laterUntil
        items[index].actionAt = undo.actionAt
        if queue?.day == undo.queueDay { queue?.decisions[undo.item] = undo.decision }
        if let event = undo.event { events.removeAll { $0.id == event } }
    }

    mutating func restore(_ id: UUID) throws {
        guard let index = items.firstIndex(where: { $0.id == id }) else { throw RevisitError.stale }
        items[index].action = nil
        items[index].laterUntil = nil
        items[index].actionAt = nil
    }

    func weekTotal(at now: Date, calendar: Calendar = .current) -> Int {
        let first = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? calendar.startOfDay(for: now)
        return Set(events.filter { $0.age >= 7 && $0.at >= first && $0.at <= now }.map(\.item)).count
    }

    func streak(at now: Date, calendar: Calendar = .current) -> Int {
        let days = Set(events.map(\.day))
        var cursor = calendar.startOfDay(for: now)
        if !days.contains(Self.day(cursor, calendar: calendar)) {
            cursor = calendar.date(byAdding: .day, value: -1, to: cursor) ?? cursor
        }
        var length = 0
        while days.contains(Self.day(cursor, calendar: calendar)),
              let previous = calendar.date(byAdding: .day, value: -1, to: cursor), previous < cursor {
            length += 1
            cursor = previous
        }
        return length
    }

    mutating func unlockMilestones(at now: Date, calendar: Calendar = .current) -> [Milestone] {
        var result: [Milestone] = []
        if streak(at: now, calendar: calendar) >= 7 && milestones.insert(.streak).inserted { result.append(.streak) }
        if Set(events.filter { $0.age >= 7 }.map(\.item)).count >= 100 && milestones.insert(.century).inserted { result.append(.century) }
        return result
    }

    func mayReview(version: String) -> Bool {
        events.count >= 2 && Set(events.map(\.day)).count >= 2 && !preferences.reviewVersions.contains(version)
    }
}
