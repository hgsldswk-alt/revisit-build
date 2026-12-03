import Foundation
import UIKit
import XCTest
@testable import Revisit

final class CoreFeatureTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func repository() -> Repository {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return Repository(root: root)
    }

    private func link(_ path: String, title: String = "") -> Item {
        Item.link(URL(string: "https://example.test/" + path)!, title: title, date: now)
    }

    func testManualCaptureKeepsLinkMessageAndRejectsBlank() throws {
        XCTAssertNil(CaptureText.input(" \n "))
        let entered = try XCTUnwrap(CaptureText.input(" https://example.test/manual ", at: now))
        XCTAssertEqual(entered.sourceURL?.absoluteString, "https://example.test/manual")
        XCTAssertEqual(entered.savedAt, now)
        let withMessage = try XCTUnwrap(CaptureText.input("Read before class: https://example.test/manual", at: now))
        XCTAssertEqual(withMessage.key, entered.key)
        XCTAssertTrue(withMessage.text.contains("before class"))
        XCTAssertEqual(CaptureText.input("A note")?.kind, .text)
    }

    func testSingleReminderKeepsStartAndRepeatsThenPersists() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let start = calendar.startOfDay(for: now).addingTimeInterval(9 * 3_600)
        let one = ItemReminder(date: start, frequency: .once)
        XCTAssertNil(one.next(after: start, calendar: calendar))
        let repeatReminder = ItemReminder(date: start, frequency: .weekly)
        XCTAssertEqual(repeatReminder.next(after: start.addingTimeInterval(-800_000), calendar: calendar), start)
        XCTAssertEqual(repeatReminder.next(after: start, calendar: calendar), start.addingTimeInterval(7 * 86_400))
        let repo = repository()
        let item = link("reminder")
        _ = try repo.change { state in
            state.merge([item])
            try state.edit([item.id]) { $0.reminder = repeatReminder }
        }
        XCTAssertEqual(try repo.change { _ in }.0.item(item.id)?.reminder, repeatReminder)
    }

    func testTagsNormalizeDeduplicateAndRoundTripOldAndNewItems() throws {
        XCTAssertEqual(CollectionActions.tags([" Café ", "CAFE", "Ｈｏｍｅ", "home", "", "読書"]),
                       ["Café", "Ｈｏｍｅ", "読書"])
        let stored = Data(#"{"kind":"text","title":"Older","text":"Kept","id":"00000000-0000-0000-0000-000000000001","savedAt":0}"#.utf8)
        var item = try JSONDecoder().decode(Item.self, from: stored)
        XCTAssertNil(item.tags)
        XCTAssertNil(item.trashedAt)
        item.tags = CollectionActions.tags(["archived", "読書"])
        let restored = try JSONDecoder().decode(Item.self, from: JSONEncoder().encode(item))
        XCTAssertEqual(restored.tags, ["archived", "読書"])
        XCTAssertTrue(restored.valid)
    }

    func testTrashHidesFromQueueAndRestoresPreviousStatus() throws {
        var state = Library()
        let active = link("waiting")
        var archived = link("archived")
        archived.action = .archive
        state.merge([active, archived])
        state.prepare(at: now)
        try state.trash([active.id, archived.id], at: now)
        XCTAssertTrue(state.queue?.remaining.isEmpty == true)
        XCTAssertTrue(state.activeItems.isEmpty)
        XCTAssertNil(state.item(active.id))
        try state.restoreTrash(archived.id, at: now)
        XCTAssertEqual(state.item(archived.id)?.action, .archive)
        XCTAssertThrowsError(try state.deleteTrash(archived.id))
        try state.deleteTrash(active.id)
        XCTAssertFalse(state.items.contains { $0.id == active.id })
    }

    func testPinOnlyReordersCollectionAndDoesNotChangeDailyQueue() {
        let old = link("old")
        var recent = link("new")
        recent.savedAt = now.addingTimeInterval(1)
        var pinned = old
        pinned.pinnedAt = now.addingTimeInterval(2)
        XCTAssertEqual(CollectionActions.ordered([recent, pinned]).map(\.id), [old.id, recent.id])
        XCTAssertEqual(Library.choose([recent, pinned], count: 2, at: now), Library.choose([recent, old], count: 2, at: now))
    }

    func testDirectShareAndFolderRetainPayloadButExcludeTrash() throws {
        let repo = repository()
        var shared = link("share", title: "Reading list")
        shared.group = "Personal"
        shared.manualGroup = true
        shared.text = "A useful source"
        shared.reminder = ItemReminder(date: now)
        XCTAssertTrue(CollectionShare.text(shared).contains("https://example.test/share"))
        var trashed = link("trashed")
        trashed.group = "Personal"
        trashed.trashedAt = now
        var state = Library()
        state.items = [shared, trashed]
        let data = try CollectionShare.folder("Personal", state: state, repository: repo)
        let folder = try Transfer.preview(data, as: .sharedFolder, at: now)
        XCTAssertEqual(folder.candidates.map(\.id), [shared.id])
        XCTAssertEqual(folder.groups, ["Personal"])
        XCTAssertNil(folder.candidates.first?.reminder)
        XCTAssertThrowsError(try Transfer.preview(Transfer.backup(from: state, repository: repo), as: .sharedFolder))
    }

    @MainActor func testLinkQRRoundTripAndRejectsNonWebPayload() throws {
        let url = try XCTUnwrap(LinkCode.url("https://example.test/one?q=two"))
        let image = try XCTUnwrap(LinkCodeSheet.image(url))
        let data = try XCTUnwrap(image.pngData())
        XCTAssertEqual(try LinkCode.read(data), url)
        XCTAssertNil(LinkCode.url("file:///private/file"))
        XCTAssertNil(LinkCode.url("https://name:password@example.test"))
    }

    func testBatchMoveReminderAndTrashRequireValidSelection() throws {
        let first = link("first")
        let second = link("second")
        var state = Library()
        state.merge([first, second])
        let ids: Set<UUID> = [first.id, second.id]
        XCTAssertThrowsError(try state.move([first.id, UUID()], to: "place"))
        XCTAssertNotEqual(state.item(first.id)?.group, "place")
        try state.move(ids, to: "place")
        try state.edit(ids) { $0.reminder = ItemReminder(date: now.addingTimeInterval(3_600)) }
        XCTAssertTrue(state.activeItems.allSatisfy { $0.group == "place" && $0.reminder != nil })
        try state.trash(ids, at: now)
        XCTAssertTrue(state.activeItems.isEmpty)
        XCTAssertEqual(state.items.count, 2)
    }

    func testMessageDateIsProposedAndURLDigitsAreIgnored() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let message = "Review https://example.test/2098-11-11 on 2099-07-26 14:40"
        let proposal = try XCTUnwrap(CaptureText.reminder(in: message, after: now, calendar: calendar))
        let schedule: [Calendar.Component] = [.year, .month, .day, .hour, .minute]
        XCTAssertEqual(schedule.map { calendar.component($0, from: proposal) }, [2099, 7, 26, 14, 40])
        XCTAssertNil(CaptureText.reminder(in: "See https://example.test/2099-11-11", after: now, calendar: calendar))
        XCTAssertNil(CaptureText.input(message)?.reminder)
    }

    func testBookmarkHTMLRoundTripsAndCSVProtectsFormulaCells() throws {
        var bookmark = link("links?a=1&b=2", title: "<An & entry>")
        bookmark.tags = ["project", "idea"]
        let note = Item(kind: .text, title: "=A1", text: "Line 1, \"quote\"\nLine 2")
        let html = BookmarkFormat.html.data([bookmark, note])
        let imported = try Transfer.preview(html, as: .bookmarks, at: now)
        XCTAssertEqual(imported.candidates.map(\.title), ["<An & entry>"])
        XCTAssertEqual(imported.candidates.first?.sourceURL, bookmark.sourceURL)
        let csv = String(decoding: BookmarkFormat.csv.data([bookmark, note]), as: UTF8.self)
        XCTAssertTrue(csv.hasPrefix("\u{FEFF}"))
        XCTAssertTrue(csv.contains("\"'=A1\""))
        XCTAssertTrue(csv.contains("Line 1, \"\"quote\"\"\nLine 2"))
    }

    func testLocalFileCaptureRestoreAndPurgePersistBytes() throws {
        let repo = repository()
        let bytes = Data("local share attachment".utf8)
        let file = SavedFile.make(name: "../Reading.pdf", data: bytes)
        let item = Item(kind: .file, title: "", file: file)
        XCTAssertTrue(file.valid)
        XCTAssertFalse(file.name.contains("/"))
        try repo.enqueue([IncomingItem(item: item, image: nil, file: bytes)])
        let state = try repo.change { _ in }.0
        XCTAssertEqual(state.item(item.id)?.file, file)
        XCTAssertEqual(try repo.attachmentData(file.path), bytes)
        let preview = try Transfer.preview(Transfer.backup(from: state, repository: repo), as: .backup, at: now)
        XCTAssertEqual(preview.media[file.path], bytes)
        _ = try repo.change { try $0.trash([item.id], at: self.now) }
        XCTAssertEqual(try repo.attachmentData(file.path), bytes)
        _ = try repo.change { try $0.deleteTrash(item.id) }
        XCTAssertThrowsError(try repo.attachmentData(file.path))
    }

    func testInstagramDeflatedZIPUsesSavedRowsAndKeepsTimestamp() throws {
        let fixture = """
        UEsDBBQAAAAIAIucg119HpN3fAAAAJgAAAAuAAAAeW91cl9pbnN0YWdyYW1fYWN0aXZpdHkvc2F2ZWQvc2F2ZWRfcG9zdHMuanNvbi2LwQqDMBAFf6W8s5j2VMi5f9BjKbJo1IVsEpLVFCT/XqSdwzCXOVBod9Pws7iJCfZ1QFm9g8Vjk+Q5LAUdimYOyyCUhomUYA88z+0Sw9lrdjMsVtVUrDG11p5DUVoyST9GMcn4OJKf+aNbdgYdlMUVJUmwt/v1T2vt3b5QSwMEFAAAAAgAi5yDXU5B1NYJAAAABwAAABUAAABwcml2YXRlL21lc3NhZ2VzLmpzb27LTM/LL0pNAQBQSwECFAAUAAAACACLnINdfR6Td3wAAACYAAAALgAAAAAAAAAAAAAAgAEAAAAAeW91cl9pbnN0YWdyYW1fYWN0aXZpdHkvc2F2ZWQvc2F2ZWRfcG9zdHMuanNvblBLAQIUABQAAAAIAIucg11OQdTWCQAAAAcAAAAVAAAAAAAAAAAAAACAAcgAAABwcml2YXRlL21lc3NhZ2VzLmpzb25QSwUGAAAAAAIAAgCfAAAABAEAAAAA
        """
        let folder = repository().root
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("saved.zip")
        let bytes = try XCTUnwrap(Data(base64Encoded: fixture))
        try bytes.write(to: url)
        let result = try Transfer.load(url, as: .instagram, at: now)
        XCTAssertEqual(result.candidates.map(\.title), ["Dumplings"])
        XCTAssertEqual(result.candidates.first?.savedAt, Date(timeIntervalSince1970: 1_700_000_000))
        var corrupted = bytes
        corrupted[90] ^= 0xff
        try corrupted.write(to: url)
        XCTAssertThrowsError(try Transfer.load(url, as: .instagram, at: now))
    }

    func testInstagramHTMLAcceptsSavedPostAndKeepsDisplayedDate() throws {
        let html = """
        <html><h1>Saved posts</h1><div>
        <a href="https://www.instagram.com/reel/localfixture/">A trip</a>
        <div>Nov 14, 2023 10:13 pm</div></div></html>
        """
        let result = try Transfer.preview(Data(html.utf8), as: .instagram, at: now)
        let item = try XCTUnwrap(result.candidates.first)
        XCTAssertEqual(item.title, "A trip")
        XCTAssertEqual(item.importedWithoutDate, false)
        let calendar = Calendar(identifier: .gregorian)
        let schedule: [Calendar.Component] = [.year, .month, .day, .hour, .minute]
        XCTAssertEqual(schedule.map { calendar.component($0, from: item.savedAt) }, [2023, 11, 14, 22, 13])
    }

    func testOriginalPageExtractsMetadataAndEnrichesWithoutOverwritingUserFields() throws {
        let html = """
        <html><head><meta property="og:title" content="Notes &amp; maps">
        <meta name="description" content="A walking guide for the eastern hills."></head>
        <body><article><p>The old trail starts by the east entrance.</p></article></body></html>
        """
        let original = link("original")
        let captured = try LocalContent.page(html, source: original.sourceURL, at: now)
        XCTAssertEqual(captured.title, "Notes & maps")
        XCTAssertTrue(LocalContent.summary(captured)?.contains("walking guide") == true)
        var state = Library()
        var noted = original
        noted.note = "My note"
        state.merge([noted])
        XCTAssertEqual(state.merge([captured], updatingContent: true), 0)
        XCTAssertEqual(state.item(original.id)?.title, "Notes & maps")
        XCTAssertEqual(state.item(original.id)?.note, "My note")
    }

    func testRecipeExtractsIngredientAndOrderedNestedSteps() throws {
        let html = """
        <script type="application/ld+json">
        {"@type":"Recipe","name":"Tea","recipeIngredient":["Tea leaves","Water"],
        "recipeInstructions":[{"@type":"HowToSection","itemListElement":[{"text":"Heat water"},{"text":"Steep 3 minutes"}]}]}
        </script>
        """
        let item = try LocalContent.page(html, at: now)
        XCTAssertEqual(item.recipe?.ingredients, ["Tea leaves", "Water"])
        XCTAssertEqual(item.recipe?.steps, ["Heat water", "Steep 3 minutes"])
        XCTAssertTrue(item.valid)
        XCTAssertEqual(LocalContent.recipe(in: "食材\n水\n做法\n1. 烧开")?.steps, ["烧开"])
    }

    func testMapReadsCoordinatesAndKeepsAddressForRouting() throws {
        let url = try XCTUnwrap(URL(string: "https://maps.apple.com/?ll=35.68,139.76&q=Garden"))
        let place = try XCTUnwrap(LocalContent.place(in: "", url: url))
        XCTAssertEqual(place.label, "Garden")
        XCTAssertEqual(place.coordinates?.latitude, 35.68)
        XCTAssertEqual(place.coordinates?.longitude, 139.76)
        let address = LocalContent.place(in: "地址： 新宿区西新宿二丁目", url: nil)
        XCTAssertEqual(address?.label, "新宿区西新宿二丁目")
        XCTAssertNil(address?.coordinates)
    }

    func testNaturalLanguageAnswerCitesSaveAndIgnoresTrashedSources() {
        var active = link("tea", title: "Jasmine tea")
        active.recipe = SavedRecipe(ingredients: ["Water", "Jasmine tea leaves"], steps: ["Steep for three minutes"])
        var hidden = active
        hidden.id = UUID()
        hidden.trashedAt = now
        let matches = CollectionQuestions.answer("What ingredients do I need for jasmine tea?", items: [active, hidden])
        XCTAssertEqual(matches.map(\.id), [active.id])
        XCTAssertTrue(matches.first?.quote.contains("Jasmine tea leaves") == true)
        XCTAssertTrue(CollectionQuestions.answer("telescope", items: [active]).isEmpty)
    }
}
