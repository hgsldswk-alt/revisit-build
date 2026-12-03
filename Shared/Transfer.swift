import Foundation

enum TransferKind: String { case bookmarks, reddit, instagram, backup, savedPage, sharedFolder }

struct ImportPreview {
    var candidates: [Item]
    var invalid: Int
    var media: [String: Data] = [:]
    var groups: [String] = []
    var rules: [GroupRule] = []
    var events: [ReviewEvent] = []
    var milestones: Set<Milestone> = []
    var shownMilestones: Set<Milestone> = []
    var enrichDuplicates = false

    func counts(in state: Library) -> (added: Int, duplicate: Int, invalid: Int) {
        var keys = Set(state.items.map(\.key))
        let fresh = candidates.filter { keys.insert($0.key).inserted }.count
        return (fresh, candidates.count - fresh, invalid)
    }

    func apply(to state: inout Library, repository: Repository) throws -> Int {
        if enrichDuplicates {
            let activeKeys = Set(state.activeItems.map(\.key))
            state.merge(candidates.filter { activeKeys.contains($0.key) }, updatingContent: true)
        }
        var keys = Set(state.items.map(\.key))
        let fresh = candidates.filter { keys.insert($0.key).inserted }
        var updated = state
        updated.groups = Array(Set(updated.groups + groups)).sorted()
        let domains = Set(updated.rules.map(\.domain))
        updated.rules += rules.filter { !domains.contains($0.domain) }
        try repository.restoreAttachments(media, for: fresh)
        let start = updated.items.count
        let count = updated.merge(fresh)
        var ids: [UUID: UUID] = [:]
        for (old, saved) in zip(fresh, updated.items.dropFirst(start)) { ids[old.id] = saved.id }
        var eventIDs = Set(updated.events.map(\.id))
        for var event in events {
            guard let id = ids[event.item], eventIDs.insert(event.id).inserted else { continue }
            event.item = id
            updated.events.append(event)
        }
        updated.milestones.formUnion(milestones)
        updated.shownMilestones.formUnion(shownMilestones)
        guard updated != state else { return 0 }
        state = updated
        return count
    }

    func changesLibrary(_ state: Library) -> Bool {
        let domains = Set(state.rules.map(\.domain))
        let canEnrich = enrichDuplicates && candidates.contains { item in
            guard let current = state.activeItems.first(where: { $0.key == item.key }) else { return false }
            var enriched = current
            LocalContent.enrich(&enriched, from: item)
            enriched.group = current.group
            return enriched != current
        }
        return canEnrich || counts(in: state).added > 0 || groups.contains { !state.groups.contains($0) }
            || rules.contains { !domains.contains($0.domain) }
            || !milestones.isSubset(of: state.milestones)
            || !shownMilestones.isSubset(of: state.shownMilestones)
    }
}

private struct Backup: Codable {
    var version = 1
    var items: [Item]
    var media: [String: Data]
    var groups: [String]
    var rules: [GroupRule]
    var events: [ReviewEvent]
    var milestones: Set<Milestone>
    var shownMilestones: Set<Milestone>
    var folder: Bool?
}

private struct LossyItem: Decodable {
    let value: Item?
    init(from decoder: Decoder) throws { value = try? Item(from: decoder) }
}

private struct ReadBackup: Decodable {
    var version: Int
    var items: [LossyItem]
    var media: [String: Data]
    var groups: [String]
    var rules: [GroupRule]
    var events: [ReviewEvent]
    var milestones: Set<Milestone>
    var shownMilestones: Set<Milestone>
    var folder: Bool?
}

enum Transfer {
    static let backupLimit = 128 * 1024 * 1024
    static let importLimit = 16 * 1024 * 1024
    static let rowLimit = 50_000

    static func load(_ url: URL, as kind: TransferKind, at date: Date = .now) throws -> ImportPreview {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        if kind == .instagram, url.pathExtension.lowercased() == "zip" {
            return try InstagramImport.archive(url, at: date)
        }
        let limit = kind == .backup || kind == .sharedFolder ? backupLimit : importLimit
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw RevisitError.tooLarge }
        return try preview(data, as: kind, at: date)
    }

    static func preview(_ data: Data, as kind: TransferKind, at date: Date = .now) throws -> ImportPreview {
        if kind == .backup || kind == .sharedFolder { return try backupPreview(data, folderOnly: kind == .sharedFolder) }
        guard data.count <= importLimit else { throw RevisitError.tooLarge }
        guard let decoded = String(data: data, encoding: .utf8) else { throw RevisitError.invalidFile }
        let text = decoded.hasPrefix("\u{FEFF}") ? String(decoded.dropFirst()) : decoded
        let result: ImportPreview
        switch kind {
        case .bookmarks: result = try bookmarks(text, date: date)
        case .reddit: result = try reddit(text, date: date)
        case .instagram: result = try InstagramImport.document(text, at: date)
        case .savedPage: result = ImportPreview(candidates: [try LocalContent.page(text, at: date)], invalid: 0, enrichDuplicates: true)
        case .backup, .sharedFolder: throw RevisitError.invalidFile
        }
        guard result.candidates.count + result.invalid <= rowLimit else { throw RevisitError.tooLarge }
        return result
    }

    static func backup(from state: Library, repository: Repository, folder: Bool = false) throws -> Data {
        var media: [String: Data] = [:]
        var total = 0
        for path in Set(state.items.flatMap({ [$0.attachment, $0.file?.path].compactMap { $0 } })) {
            let data = try repository.attachmentData(path)
            guard data.count <= backupLimit - total, total + data.count <= backupLimit * 3 / 4 else { throw RevisitError.tooLarge }
            guard validMedia(data, path: path) else { throw RevisitError.invalidFile }
            total += data.count
            media[path] = data
        }
        let payload = Backup(items: state.items, media: media, groups: state.groups, rules: state.rules,
                             events: state.events, milestones: state.milestones, shownMilestones: state.shownMilestones,
                             folder: folder ? true : nil)
        let data = try JSONEncoder().encode(payload)
        guard data.count <= backupLimit else { throw RevisitError.tooLarge }
        return data
    }

    private static func backupPreview(_ data: Data, folderOnly: Bool) throws -> ImportPreview {
        guard data.count <= backupLimit else { throw RevisitError.tooLarge }
        guard let backup = try? JSONDecoder().decode(ReadBackup.self, from: data), backup.version == 1,
              !folderOnly || backup.folder == true else {
            throw RevisitError.invalidFile
        }
        guard backup.items.count <= rowLimit, backup.rules.count <= rowLimit, backup.groups.count <= rowLimit,
              backup.events.count <= rowLimit * 8 else { throw RevisitError.tooLarge }
        let groups = Array(Set(backup.groups.filter { RuleCode.nameValid($0) && BuiltIn(rawValue: $0) == nil })).sorted()
        let allowed = Set(groups + BuiltIn.allCases.map(\.rawValue))
        var domains = Set<String>()
        let rules = backup.rules.filter { allowed.contains($0.group) && RuleCode.domainValid($0.domain) && domains.insert($0.domain).inserted }
        let events = backup.events.filter {
            (0...366_000).contains($0.age)
                && $0.day.range(of: #"^\d+-\d+-\d+-\d+$"#, options: .regularExpression) != nil
                && $0.at.timeIntervalSince1970.isFinite
        }
        var result = ImportPreview(candidates: [], invalid: backup.items.count, groups: groups, rules: rules,
                                   events: events, milestones: backup.milestones,
                                   shownMilestones: backup.shownMilestones.intersection(backup.milestones))
        var ids = Set<UUID>()
        var rejectedMedia = Set<String>()
        for entry in backup.items {
            guard var item = entry.value, item.valid, ids.insert(item.id).inserted else { continue }
            if let group = item.group, !allowed.contains(group) { item.group = nil; item.manualGroup = nil }
            if let path = item.attachment ?? item.file?.path, result.media[path] == nil {
                guard !rejectedMedia.contains(path), let image = backup.media[path],
                      validMedia(image, path: path) else { rejectedMedia.insert(path); continue }
                result.media[path] = image
            }
            if item.group != nil { item.manualGroup = true }
            result.candidates.append(item)
            result.invalid -= 1
        }
        return result
    }

    private static func bookmarks(_ text: String, date: Date) throws -> ImportPreview {
        guard text.range(of: #"(?i)<(?:!doctype\s+netscape-bookmark-file-1|html\b|dl\b|a\b)"#, options: .regularExpression) != nil
        else { throw RevisitError.invalidFile }
        let regex = try NSRegularExpression(pattern: #"(?is)<a\b((?:"[^"]*"|'[^']*'|[^'">])*)>(.*?)</a\s*>"#)
        let input = text as NSString
        var result = ImportPreview(candidates: [], invalid: 0)
        regex.enumerateMatches(in: text, range: NSRange(location: 0, length: input.length)) { hit, _, stop in
            guard let hit else { return }
            if result.candidates.count + result.invalid > self.rowLimit { stop.pointee = true; return }
            let attrs = input.substring(with: hit.range(at: 1))
            guard let href = self.attribute("href", in: attrs), let url = Item.webURL(self.entities(href)) else {
                result.invalid += 1
                return
            }
            let title = self.entities(input.substring(with: hit.range(at: 2)).replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let seconds = self.attribute("add_date", in: attrs).flatMap(Double.init)
            let original = seconds.flatMap { value in
                value.isFinite && value > 0 && value <= date.timeIntervalSince1970 ? Date(timeIntervalSince1970: value) : nil
            }
            var item = Item.link(url, title: String(title.prefix(2_000)), date: original ?? date)
            item.importedWithoutDate = original == nil
            if item.valid { result.candidates.append(item) } else { result.invalid += 1 }
        }
        return result
    }

    static func attribute(_ name: String, in input: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "(?i)(?:^|\\s)" + name + #"\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#)
        else { return nil }
        let string = input as NSString
        guard let match = regex.firstMatch(in: input, range: NSRange(location: 0, length: string.length)) else { return nil }
        return (1...3).first(where: { match.range(at: $0).location != NSNotFound }).map { string.substring(with: match.range(at: $0)) }
    }

    static func entities(_ value: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"&(#x[0-9a-fA-F]{1,6}|#[0-9]{1,7}|[a-zA-Z]{2,8});"#)
        else { return value }
        let source = value as NSString
        let result = NSMutableString(string: value)
        for hit in regex.matches(in: value, range: NSRange(location: 0, length: source.length)).reversed() {
            let name = source.substring(with: hit.range(at: 1))
            let radix = name.hasPrefix("#x") ? 16 : 10
            let digits = name.dropFirst(radix == 16 ? 2 : 1)
            let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " "]
            let decoded = named[name] ?? (name.hasPrefix("#") ? UInt32(digits, radix: radix).flatMap { UnicodeScalar($0) }.map { String($0) } : nil)
            if let decoded { result.replaceCharacters(in: hit.range, with: decoded) }
        }
        return result as String
    }

    private static func validMedia(_ data: Data, path: String) -> Bool {
        if path.hasPrefix("Files/") {
            return !data.isEmpty && data.count <= SavedFile.limit && path == "Files/" + Item.digest(data)
        }
        return JPEG.valid(data) && path == "Attachments/" + Item.digest(data) + ".jpg"
    }

    private static func reddit(_ text: String, date: Date) throws -> ImportPreview {
        var rows = try csv(text)
        guard !rows.isEmpty else { throw RevisitError.invalidFile }
        let headings = rows.removeFirst().map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let links = ["permalink", "url", "link"].compactMap { headings.firstIndex(of: $0) }
        guard !links.isEmpty else { throw RevisitError.invalidFile }
        let title = headings.firstIndex(of: "title")
        let body = ["body", "text", "selftext"].compactMap { headings.firstIndex(of: $0) }.first
        let time = ["created_utc", "saved_at", "date"].compactMap { headings.firstIndex(of: $0) }.first
        let iso = ISO8601DateFormatter()
        var result = ImportPreview(candidates: [], invalid: 0)
        for row in rows where row.contains(where: { !$0.isEmpty }) {
            func value(_ index: Int?) -> String {
                guard let index, row.indices.contains(index) else { return "" }
                return row[index].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let url = links.lazy.compactMap { index -> URL? in
                let link = value(index)
                return Item.webURL(link.hasPrefix("/r/") ? "https://www.reddit.com" + link : link)
            }.first
            guard let url else { result.invalid += 1; continue }
            let timeValue = value(time)
            let original = Double(timeValue).flatMap { seconds in
                seconds.isFinite && seconds > 0 && seconds <= date.timeIntervalSince1970 ? Date(timeIntervalSince1970: seconds) : nil
            } ?? iso.date(from: timeValue).flatMap { $0 <= date ? $0 : nil }
            var item = Item.link(url, title: String(value(title).prefix(2_000)), text: String(value(body).prefix(100_000)), date: original ?? date)
            item.importedWithoutDate = original == nil
            if item.valid { result.candidates.append(item) } else { result.invalid += 1 }
        }
        return result
    }

    private static func csv(_ text: String) throws -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var afterQuote = false
        var iterator = text.makeIterator()
        while let character = iterator.next() {
            if quoted {
                if character == "\"" { quoted = false; afterQuote = true }
                else { field.append(character) }
                continue
            }
            if character == "\"" && afterQuote {
                field.append("\"")
                quoted = true
                afterQuote = false
            } else if character == "," {
                row.append(field)
                guard row.count <= 256 else { throw RevisitError.tooLarge }
                field = ""
                afterQuote = false
            } else if character.isNewline {
                rows.append(row + [field])
                guard rows.count <= rowLimit + 1 else { throw RevisitError.tooLarge }
                row = []
                field = ""
                afterQuote = false
            } else if character == "\"" && field.isEmpty {
                quoted = true
            } else {
                guard !afterQuote, character != "\"" else { throw RevisitError.invalidFile }
                field.append(character)
            }
        }
        guard !quoted else { throw RevisitError.invalidFile }
        if !row.isEmpty || !field.isEmpty || afterQuote { rows.append(row + [field]) }
        return rows
    }
}
