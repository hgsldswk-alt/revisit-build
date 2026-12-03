import Foundation

enum ReminderRepeat: String, Codable, CaseIterable {
    case once, daily, weekly, monthly
}

struct ItemReminder: Codable, Equatable {
    var date: Date
    var frequency: ReminderRepeat = .once
    var valid: Bool { (0...253_402_300_799).contains(date.timeIntervalSince1970) }

    static func capacity(dailyEnabled: Bool) -> Int { dailyEnabled ? 28 : 60 }

    func next(after now: Date, calendar: Calendar = .current) -> Date? {
        if frequency == .once { return date > now ? date : nil }
        guard date <= now else { return date }
        guard let components = repeatingComponents(calendar: calendar) else { return nil }
        return calendar.nextDate(after: now, matching: components, matchingPolicy: .strict)
    }

    func repeatingComponents(calendar: Calendar) -> DateComponents? {
        guard frequency != .once else { return nil }
        var fields: Set<Calendar.Component> = [.hour, .minute, .second]
        if frequency == .weekly { fields.insert(.weekday) }
        if frequency == .monthly { fields.insert(.day) }
        return calendar.dateComponents(fields, from: date)
    }
}

struct SavedRecipe: Codable, Equatable {
    var ingredients: [String]
    var steps: [String]

    var valid: Bool {
        !ingredients.isEmpty && !steps.isEmpty && ingredients.count <= 80 && steps.count <= 80
            && (ingredients + steps).allSatisfy { !$0.isEmpty && $0.utf8.count <= 4_000 }
    }
}

struct SavedPlace: Codable, Equatable {
    var label: String
    var latitude: Double?
    var longitude: Double?

    var coordinates: (latitude: Double, longitude: Double)? {
        guard let latitude, let longitude, (-90...90).contains(latitude), (-180...180).contains(longitude) else {
            return nil
        }
        return (latitude, longitude)
    }

    var valid: Bool {
        !label.isEmpty && label.utf8.count <= 2_000
            && ((latitude == nil && longitude == nil) || coordinates != nil)
    }
}

struct SavedFile: Codable, Equatable {
    static let limit = 24 * 1024 * 1024
    var path: String
    var name: String

    var valid: Bool {
        path.range(of: #"^Files/[a-f0-9]{64}$"#, options: .regularExpression) != nil
            && !name.isEmpty && name.utf8.count <= 240 && name != "." && name != ".."
            && !name.contains("/") && !name.contains("\\") && name.rangeOfCharacter(from: .controlCharacters) == nil
    }

    static func make(name: String, data: Data) -> Self {
        let safe = name.components(separatedBy: CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\")))
            .filter { !$0.isEmpty }.joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Self(path: "Files/" + Item.digest(data), name: Self.name(safe))
    }

    private static func name(_ value: String) -> String {
        let clipped = CaptureText.clipped(value, bytes: 240)
        return clipped.isEmpty || clipped == "." || clipped == ".." ? L.t("core.kind.file") : clipped
    }
}

enum CollectionActions {
    static func tags(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return Array(values.lazy.map {
            CaptureText.clipped($0.trimmingCharacters(in: .whitespacesAndNewlines), bytes: 96)
        }.filter { !$0.isEmpty && seen.insert(Self.tagKey($0)).inserted }.prefix(20))
    }

    static func tagKey(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    static func ordered(_ items: [Item]) -> [Item] {
        items.sorted {
            if $0.pinnedAt != $1.pinnedAt {
                return ($0.pinnedAt ?? .distantPast) > ($1.pinnedAt ?? .distantPast)
            }
            if $0.savedAt != $1.savedAt { return $0.savedAt > $1.savedAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }
}

extension Library {
    var activeItems: [Item] { items.filter { $0.trashedAt == nil } }

    mutating func edit(_ selected: Set<UUID>, apply: (inout Item) -> Void) throws {
        let indices = items.indices.filter { selected.contains(items[$0].id) && items[$0].trashedAt == nil }
        guard !selected.isEmpty, indices.count == selected.count else { throw RevisitError.stale }
        for index in indices { apply(&items[index]) }
    }

    mutating func move(_ selected: Set<UUID>, to group: String) throws {
        guard BuiltIn(rawValue: group) != nil || groups.contains(group) else { throw RevisitError.stale }
        try edit(selected) {
            $0.group = group
            $0.manualGroup = true
        }
    }

    mutating func trash(_ selected: Set<UUID>, at date: Date) throws {
        try edit(selected) { $0.trashedAt = date }
        queue?.ids.removeAll { selected.contains($0) }
        for id in selected { queue?.decisions.removeValue(forKey: id) }
        prepare(at: date)
    }

    mutating func restoreTrash(_ id: UUID, at date: Date) throws {
        guard let index = items.firstIndex(where: { $0.id == id && $0.trashedAt != nil }) else { throw RevisitError.stale }
        items[index].trashedAt = nil
        prepare(at: date)
    }

    mutating func deleteTrash(_ id: UUID) throws {
        guard let index = items.firstIndex(where: { $0.id == id && $0.trashedAt != nil }) else { throw RevisitError.stale }
        items.remove(at: index)
    }
}

enum CaptureText {
    static func clipped(_ value: String, bytes: Int) -> String {
        var count = 0
        return String(value.prefix { character in
            count += String(character).utf8.count
            return count <= bytes
        })
    }

    static func links(_ text: String) -> [URL] {
        if let explicit = try? NSRegularExpression(pattern: #"(?i)https?://[^\s<>"「」『』]+"#) {
            let matches = explicit.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { result -> URL? in
                guard let range = Range(result.range, in: text) else { return nil }
                return Item.webURL(String(text[range]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;!?，。；！？")))
            }
            if !matches.isEmpty { return matches }
        }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { $0.url.flatMap { Item.webURL($0.absoluteString) } }
    }

    static func input(_ value: String, title: String = "", at date: Date = .now) -> Item? {
        let phrase = clipped(value.trimmingCharacters(in: .whitespacesAndNewlines), bytes: 160_000)
        guard !phrase.isEmpty else { return nil }
        if !phrase.contains(where: \.isWhitespace), let url = Item.webURL(phrase) {
            return .link(url, title: title, date: date)
        }
        if let url = links(phrase).first {
            return .link(url, title: title, text: phrase, date: date)
        }
        let heading = phrase.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return Item(kind: .text, title: title.isEmpty ? clipped(heading, bytes: 200) : title, text: phrase, savedAt: date)
    }

    static func reminder(in value: String, after now: Date = .now, calendar: Calendar = .current) -> Date? {
        let text = clipped(value.replacingOccurrences(of: #"https?://\S+"#, with: " ", options: .regularExpression),
                           bytes: 16_000)
        if let exact = explicitDate(in: text, after: now, timeZone: calendar.timeZone) { return exact }
        guard let dates = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return nil }
        return dates.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match -> Date? in
            guard let date = match.date, let range = Range(match.range, in: text) else { return nil }
            let phrase = String(text[range])
            let hasTime = phrase.range(of: #"(?i)\d\s*[:時时点點]|\d\s*[ap]\.?m\.?\b|noon|midnight|正午"#,
                                       options: .regularExpression) != nil
            let candidate = hasTime ? date : (calendar.date(bySettingHour: 9, minute: 0, second: 0, of: date) ?? date)
            return candidate > now ? candidate : nil
        }.first
    }

    private static func explicitDate(in text: String, after now: Date, timeZone: TimeZone) -> Date? {
        let pattern = #"(?<!\d)(\d{4})[-/.年](\d{1,2})[-/.月](\d{1,2})日?[ T　]+(\d{1,2})(?::|時|时|点|點)(\d{1,2})?(?:分)?(?![\d:Z+\-])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let parts = (1...5).map { match.range(at: $0).location == NSNotFound ? 0 : Int((text as NSString).substring(with: match.range(at: $0))) ?? 0 }
            guard (1970...9999).contains(parts[0]), (1...12).contains(parts[1]), (1...31).contains(parts[2]),
                  (0...23).contains(parts[3]), (0...59).contains(parts[4]) else { continue }
            let fields = DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4])
            guard fields.isValidDate(in: calendar), let date = calendar.date(from: fields), date > now else { continue }
            return date
        }
        return nil
    }
}
