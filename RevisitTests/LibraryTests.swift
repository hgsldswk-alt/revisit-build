import Foundation
import ImageIO
import UIKit
import XCTest
@testable import Revisit

final class LibraryTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_790_000_000)
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }

    private func time(_ days: Int) -> Date { calendar.date(byAdding: .day, value: days, to: base)! }

    private func item(_ token: String, host: String = "notes.example", since days: Int) -> Item {
        let path = token.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
        return Item.link(URL(string: "https://\(host)/\(path)")!, title: token, date: time(-days))
    }

    private func repository() -> Repository {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return Repository(root: folder)
    }

    func testQueueStaysFixedAcrossRelaunchAndSelectsOldestWithSourceSpacing() throws {
        let a = item("a", since: 90)
        let b = item("b", since: 80)
        let c = item("c", host: "fieldnotes.example", since: 60)
        let d = item("d", host: "kitchen.example", since: 10)
        let repo = repository()
        let initial = try repo.change { state in
            state.merge([d, b, c, a])
            state.prepare(at: self.base, calendar: self.calendar)
        }.0
        XCTAssertEqual(initial.queue?.ids, [a.id, c.id, b.id])
        let older = item("new-arrival", since: 120)
        try repo.enqueue([IncomingItem(item: older, image: nil)])
        let reopened = try repo.change { $0.prepare(at: self.base.addingTimeInterval(60), calendar: self.calendar) }.0
        XCTAssertEqual(reopened.queue, initial.queue)
        let tomorrow = try repo.change { $0.prepare(at: self.time(1), calendar: self.calendar) }.0
        XCTAssertEqual(tomorrow.queue?.ids.first, older.id)
    }

    func testSourceSpacingUsesAnAlternateStartWhenPossible() {
        let a = item("a", since: 100)
        let b = item("b", host: "b.example", since: 99)
        let c = item("c", host: "b.example", since: 98)
        XCTAssertEqual(Library.choose([a, b, c], count: 3, at: base), [b.id, a.id, c.id])
    }

    func testFeedbackSubjectRoundTripsAfterURLPercentEncoding() throws {
        let url = try XCTUnwrap(Launch.feedbackURL)
        XCTAssertEqual(url.scheme, "mailto")
        XCTAssertTrue(url.absoluteString.contains("Saved%20%26%20Revisit%20"))
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first?.value, "Saved & Revisit " + Launch.version + " Feedback")
    }

    func testFreeLimitThreeAndPremiumCapAppliesAtNextDay() {
        var state = Library()
        state.merge((0..<12).map { self.item("item-\($0)", since: $0) })
        state.preferences.dailyLimit = 10
        state.prepare(at: base, calendar: calendar)
        XCTAssertEqual(state.queue?.ids.count, 3)
        state.preferences.pro = true
        state.prepare(at: base, calendar: calendar)
        XCTAssertEqual(state.queue?.ids.count, 3)
        state.prepare(at: time(1), calendar: calendar)
        XCTAssertEqual(state.queue?.ids.count, 10)
        state.preferences.dailyLimit = 11
        XCTAssertEqual(state.limit, 10)
        state.preferences.dailyLimit = -2
        XCTAssertEqual(state.limit, 1)
    }

    func testPostponedItemOnlyReturnsAfterThreeCalendarDays() throws {
        var state = Library()
        let a = item("a", since: 40)
        state.merge([a])
        state.prepare(at: base, calendar: calendar)
        let undo = try state.process(a.id, .later, at: base, calendar: calendar)
        XCTAssertTrue(state.events.isEmpty)
        XCTAssertEqual(state.queue?.decisions[a.id], .later)
        XCTAssertEqual(state.item(a.id)?.laterUntil, calendar.startOfDay(for: time(3)))
        XCTAssertThrowsError(try state.undo(undo, at: base.addingTimeInterval(5)))
        for day in 1...2 {
            state.prepare(at: time(day), calendar: calendar)
            XCTAssertEqual(state.queue?.ids, [])
        }
        state.prepare(at: time(3), calendar: calendar)
        XCTAssertEqual(state.queue?.ids, [a.id])
    }

    func testUndoAndHistoryRestore() throws {
        let a = item("a", since: 8)
        var state = Library()
        state.merge([a])
        state.prepare(at: base, calendar: calendar)
        let undo = try state.process(a.id, .done, at: base, calendar: calendar)
        XCTAssertTrue(state.queue?.remaining.isEmpty == true)
        try state.undo(undo, at: base.addingTimeInterval(3))
        XCTAssertEqual(state.queue?.remaining, [a.id])
        XCTAssertTrue(state.events.isEmpty)
        _ = try state.process(a.id, .archive, at: base, calendar: calendar)
        try state.restore(a.id)
        XCTAssertTrue(state.item(a.id)?.isPending == true)
        XCTAssertEqual(state.queue?.remaining, [])
        state.prepare(at: time(1), calendar: calendar)
        XCTAssertEqual(state.queue?.remaining, [a.id])
        _ = try state.process(a.id, .done, at: time(1), calendar: calendar)
        XCTAssertEqual(state.weekTotal(at: time(1), calendar: calendar), 1)
    }

    func testGroupingUsesDomainContentAndExplicitChoice() {
        let examples: [(String, String, SaveKind, BuiltIn)] = [
            ("videos.example", "レシピ", .video, .recipe),
            ("vimeo.com", "", .link, .video),
            ("maps.apple.com", "", .link, .place),
            ("notes.example", "/product", .link, .shopping),
            ("fieldnotes.example", "", .link, .article),
            ("", "写一个便签", .text, .idea),
            ("random.example", "", .link, .other)
        ]
        for (host, text, kind, expected) in examples {
            XCTAssertEqual(Grouping.guess(host: host, text: text, kind: kind), expected)
        }
        var stored = item("hello", host: "city.notes.example", since: 1)
        let rules = [GroupRule(group: "idea", domain: "notes.example"), GroupRule(group: "place", domain: "city.notes.example")]
        XCTAssertEqual(Grouping.resolve(stored, rules: rules), "place")
        stored.group = "recipe"
        stored.manualGroup = true
        XCTAssertEqual(Grouping.resolve(stored, rules: rules), "recipe")
    }

    func testExtensionMergesOncePreservingOriginalStateAndAtomicFailure() throws {
        let repo = repository()
        let a = item("a", since: 19)
        let duplicate = Item.link(URL(string: "https://NOTES.example:443/a#new")!, title: "new")
        let b = Item(kind: .text, title: "B", text: "A quiet thought")
        try repo.enqueue([IncomingItem(item: a, image: nil), IncomingItem(item: duplicate, image: nil)])
        try repo.enqueue([IncomingItem(item: duplicate, image: nil), IncomingItem(item: b, image: nil)])
        XCTAssertThrowsError(try repo.enqueue([IncomingItem(item: self.item("unwritten", since: 1), image: nil),
                                               IncomingItem(item: Item(kind: .image, title: ""), image: Data([1, 2]))]))
        let merged = try repo.change { $0.prepare(at: self.base, calendar: self.calendar) }.0
        XCTAssertEqual(Set(merged.items.map(\.id)), Set([a.id, b.id]))
        _ = try repo.change { try $0.process(a.id, .done, at: self.base, calendar: self.calendar) }
        try repo.enqueue([IncomingItem(item: duplicate, image: nil)])
        let reopened = try repo.change { _ in }.0
        XCTAssertEqual(reopened.items.count, 2)
        XCTAssertEqual(reopened.item(a.id)?.title, "a")
        XCTAssertEqual(reopened.item(a.id)?.action, .done)
    }

    func testImageCompressionAndPathOnlyRecord() throws {
        let options = UIGraphicsImageRendererFormat()
        options.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 2504, height: 1300), format: options)
        let input = renderer.pngData { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2504, height: 1300))
        }
        let repo = repository()
        let item = Item(kind: .image, title: "image")
        try repo.enqueue([IncomingItem(item: item, image: input)])
        try repo.enqueue([IncomingItem(item: Item(kind: .image, title: ""), image: input)])
        let state = try repo.change { _ in }.0
        let path = try XCTUnwrap(state.item(item.id)?.attachment)
        XCTAssertTrue(Item.validAttachment(path))
        XCTAssertNil(repo.attachmentURL("../other.jpg"))
        XCTAssertEqual(state.items.count, 1)
        let jpeg = try repo.attachmentData(path)
        XCTAssertTrue(JPEG.valid(jpeg))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(max(image.width, image.height), 2048)
        let json = try String(contentsOf: repo.root.appendingPathComponent("Library.json"), encoding: .utf8)
        XCTAssertFalse(json.contains(jpeg.base64EncodedString()))
        let data = try Transfer.backup(from: state, repository: repo)
        let preview = try Transfer.preview(data, as: .backup)
        let target = repository()
        let restored = try target.change { state in try preview.apply(to: &state, repository: target) }.0
        XCTAssertEqual(restored.items.first?.attachment, path)
        XCTAssertEqual(try target.attachmentData(path), jpeg)
    }

    func testHTMLCSVAndBackupPreviewPreserveLocalDuplicatesAndPreferences() throws {
        let existing = item("a", since: 20)
        var source = Library()
        source.merge([existing, self.item("b", since: 10)])
        source.prepare(at: base, calendar: calendar)
        let second = try XCTUnwrap(source.queue?.ids.last)
        _ = try source.process(second, .archive, at: base, calendar: calendar)
        source.groups = ["Books"]
        source.rules = [GroupRule(group: "Books", domain: "books.example")]
        source.preferences.pro = true

        let origin = repository()
        let backup = try Transfer.backup(from: source, repository: origin)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: backup) as? [String: Any])
        var records = try XCTUnwrap(json["items"] as? [[String: Any]])
        records.append(["title": "bad"])
        json["items"] = records
        let preview = try Transfer.preview(JSONSerialization.data(withJSONObject: json), as: .backup)
        let target = repository()
        let restored = try target.change { state in
            var local = existing
            local.title = "Local edit"
            state.merge([local])
            state.preferences.used = [.search]
            let counts = preview.counts(in: state)
            XCTAssertEqual([counts.added, counts.duplicate, counts.invalid], [1, 1, 1])
            return try preview.apply(to: &state, repository: target)
        }
        XCTAssertEqual(restored.1, 1)
        XCTAssertEqual(restored.0.item(existing.id)?.title, "Local edit")
        XCTAssertEqual(restored.0.item(second)?.action, .archive)
        XCTAssertEqual(restored.0.events.count, 1)
        XCTAssertEqual(restored.0.groups, ["Books"])
        XCTAssertFalse(restored.0.preferences.pro)
        XCTAssertEqual(restored.0.preferences.used, [.search])

        let html = #"<DL><DT><A HREF='https://notes.example/a' ADD_DATE='1720000000'>A &amp; B</A><DT><A HREF='javascript:foo'>bad</A></DL>"#
        let bookmarks = try Transfer.preview(Data(html.utf8), as: .bookmarks, at: base)
        XCTAssertEqual(bookmarks.candidates.first?.title, "A & B")
        XCTAssertEqual(bookmarks.counts(in: restored.0).duplicate, 1)
        XCTAssertEqual(bookmarks.invalid, 1)
        let csv = "\u{FEFF}id,permalink,title\r\n1,/r/test/comments/1/demo,\"One, \"\"two\"\"\"\r\n2,bad,Invalid\r\n"
        let reddit = try Transfer.preview(Data(csv.utf8), as: .reddit, at: base)
        XCTAssertEqual(reddit.candidates.first?.title, "One, \"two\"")
        XCTAssertEqual(reddit.candidates.first?.importedWithoutDate, true)
        XCTAssertEqual(reddit.invalid, 1)
    }

    func testPerFeatureAllowanceConsumesOnlySuccessfulFreeUse() {
        var used = Set<PremiumFeature>()
        for feature in PremiumFeature.allCases {
            XCTAssertTrue(feature.allowed(pro: false, used: used))
            feature.record(pro: false, succeeded: false, used: &used)
            XCTAssertTrue(feature.allowed(pro: false, used: used))
            feature.record(pro: false, succeeded: true, used: &used)
            XCTAssertFalse(feature.allowed(pro: false, used: used))
            XCTAssertTrue(feature.allowed(pro: true, used: used))
        }
        var premium = Set<PremiumFeature>()
        PremiumFeature.search.record(pro: true, succeeded: true, used: &premium)
        XCTAssertTrue(premium.isEmpty)
    }

    func testRuleCodeWhitelistAndBoundary() throws {
        let valid = [GroupRule(group: "recipe", domain: "pantry.example"), GroupRule(group: "お気に入り", domain: "books.test")]
        XCTAssertEqual(try RuleCode.decode(RuleCode.encode(valid)), valid)
        let boundary = "REV1:a=" + String(repeating: "x", count: 53) + ".com"
        XCTAssertEqual(boundary.count, 64)
        XCTAssertEqual(try RuleCode.decode(boundary).count, 1)
        for value in ["REV2:a=x.com", "REV1:a=x.com/path", "REV1:a=http://x.com", "REV1:a=x.com;b=x.com",
                      "REV1:🧪=x.com", "REV1:a=x.com\n;b=y.com", boundary + "x", "REV1:", "REV1:a=@x.com"] {
            XCTAssertThrowsError(try RuleCode.decode(value), value)
        }
    }

    func testMilestonesAndReviewAreUniqueAndUseLocalDays() {
        var state = Library()
        let repeated = UUID()
        state.events = [
            ReviewEvent(item: repeated, day: Library.day(base, calendar: calendar), at: base, age: 10),
            ReviewEvent(item: repeated, day: Library.day(base, calendar: calendar), at: base, age: 10)
        ]
        XCTAssertFalse(state.mayReview(version: "1.0"))
        let date = time(-1)
        state.events.append(ReviewEvent(item: UUID(), day: Library.day(date, calendar: calendar), at: date, age: 10))
        XCTAssertTrue(state.mayReview(version: "1.0"))
        state.preferences.reviewVersions.insert("1.0")
        XCTAssertFalse(state.mayReview(version: "1.0"))
        XCTAssertTrue(state.mayReview(version: "1.1"))
        for day in 2...6 {
            let date = self.time(-day)
            state.events.append(ReviewEvent(item: UUID(), day: Library.day(date, calendar: self.calendar), at: date, age: 12))
        }
        XCTAssertEqual(state.unlockMilestones(at: base, calendar: calendar), [.streak])
        XCTAssertTrue(state.unlockMilestones(at: base, calendar: calendar).isEmpty)
        for _ in 0..<100 {
            state.events.append(ReviewEvent(item: UUID(), day: Library.day(base, calendar: calendar), at: base, age: 10))
        }
        XCTAssertEqual(state.unlockMilestones(at: base, calendar: calendar), [.century])
        XCTAssertTrue(state.unlockMilestones(at: base, calendar: calendar).isEmpty)
    }

    func testWidgetUsesSameQueueAndHidesPrivateFields() throws {
        let repo = repository()
        let article = item("Secret text", host: "private.example", since: 75)
        let library = try repo.change { state in
            state.merge([article])
            state.preferences.pro = true
            state.prepare(at: self.base)
        }.0
        let snapshot = try repo.readForWidget()
        XCTAssertEqual(snapshot.entry(at: base).rows.map(\.id), library.queue?.ids)
        XCTAssertNil(snapshot.rows.first?.title)
        XCTAssertNil(snapshot.rows.first?.group)
        let raw = try String(contentsOf: repo.root.appendingPathComponent("Widget.json"), encoding: .utf8)
        XCTAssertFalse(raw.contains("private.example"))
        XCTAssertFalse(raw.contains("Secret"))
    }
}
