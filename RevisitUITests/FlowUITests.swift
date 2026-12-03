import XCTest

final class FlowUITests: XCTestCase {
    private let app = XCUIApplication()
    private let runID = UUID().uuidString

    private enum Language: String, CaseIterable {
        case en, zhHans = "zh-Hans", zhHant = "zh-Hant", ja
        var locale: String {
            switch self {
            case .en: "en_US"
            case .zhHans: "zh_CN"
            case .zhHant: "zh_TW"
            case .ja: "ja_JP"
            }
        }
    }

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        executionTimeAllowance = 900
    }

    private func launch(_ language: Language = .en, reset: Bool = true, extra: [String] = ["-skip-first-paywall"]) {
        if app.state != .notRunning { app.terminate() }
        app.launchArguments = ["-seed", "-AppleLanguages", "(\(language.rawValue))", "-AppleLocale", language.locale]
            + (reset ? ["-reset-state"] : []) + extra
        app.launchEnvironment["REVISIT_TEST_STATE"] = runID
        app.launch()
    }

    private func button(_ id: String) -> XCUIElement { app.buttons.matching(identifier: id).firstMatch }
    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    private func tap(_ id: String, scrolling: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
        let control = button(id)
        if let scrolling {
            _ = control.waitForExistence(timeout: 2)
            let scroll = app.scrollViews.matching(identifier: scrolling).firstMatch
            for _ in 0..<8 {
                let bounds = scroll.exists ? scroll.frame : app.frame
                let visible = control.exists && control.isHittable &&
                    control.frame.minY >= bounds.minY && control.frame.maxY <= bounds.maxY - 4
                if visible { break }
                if scroll.exists { scroll.swipeUp() } else { app.swipeUp() }
            }
        }
        XCTAssertTrue(control.waitForExistence(timeout: 6), id, file: file, line: line)
        XCTAssertTrue(control.isHittable, id, file: file, line: line)
        control.tap()
    }

    private func shot(_ name: String) throws {
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let env = ProcessInfo.processInfo.environment
        if let dir = env["SHOTS_DIR"] ?? env["TEST_RUNNER_SHOTS_DIR"] {
            do {
                let folder = URL(fileURLWithPath: dir, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try screenshot.pngRepresentation.write(to: folder.appendingPathComponent(name + ".png"))
            } catch {
                let note = XCTAttachment(string: "Use xcresult attachment for \(name): \(error)")
                note.lifetime = .keepAlways
                add(note)
            }
        }
    }

    func testManualAddFromTodayAppearsInInbox() {
        launch()
        tap("today.add")
        let input = element("core.add.text")
        XCTAssertTrue(input.waitForExistence(timeout: 6))
        input.tap()
        input.typeText("https://core-capture.example.org/manual")
        tap("core.add.save", scrolling: "page.scroll")
        tap("tab.inbox")
        XCTAssertTrue(app.staticTexts["core-capture.example.org"].firstMatch.waitForExistence(timeout: 6))
    }

    func testReviewUndoLaterInboxShareAndRulesPreview() {
        launch()
        XCTAssertTrue(element("today.title").waitForExistence(timeout: 8))
        tap("today.start")
        let card = element("focus.card")
        XCTAssertTrue(card.waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["Lemon butter roast chicken"].firstMatch.waitForExistence(timeout: 5))
        card.swipeRight()
        tap("review.undo")
        XCTAssertTrue(app.staticTexts["Lemon butter roast chicken"].firstMatch.waitForExistence(timeout: 5))
        tap("focus.later", scrolling: "focus.scroll")
        XCTAssertTrue(app.staticTexts["Taking notes on a city walk"].firstMatch.waitForExistence(timeout: 5))
        tap("focus.back")
        tap("tab.inbox")
        tap("inbox.group.recipe", scrolling: "inbox.scroll")
        XCTAssertTrue(element("group.title").waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Lemon butter roast chicken"].firstMatch.waitForExistence(timeout: 5))
        tap("page.back")
        tap("tab.settings")
        tap("settings.share", scrolling: "settings.scroll")
        XCTAssertTrue(element("share.card").waitForExistence(timeout: 5))
        tap("share.close")
        tap("tab.today")
        tap("tab.settings")
        tap("settings.rules", scrolling: "settings.scroll")
        let field = app.textFields.matching(identifier: "rules.code").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("REV1:recipe=pantry.example")
        tap("rules.preview", scrolling: "page.scroll")
        XCTAssertTrue(element("rules.previewPanel").waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Recipes · pantry.example"].firstMatch.exists)
    }

    func testFirstPaywallAppearsOnceAndCanBeClosed() throws {
        launch(extra: ["-first-paywall"])
        XCTAssertTrue(element("paywall.panel").waitForExistence(timeout: 8))
        try shot("paid-01-paywall")
        tap("paywall.close")
        XCTAssertTrue(element("today.title").waitForExistence(timeout: 6))
        launch(reset: false, extra: [])
        XCTAssertTrue(element("today.title").waitForExistence(timeout: 8))
        XCTAssertFalse(element("paywall.panel").waitForExistence(timeout: 2))
    }

    func testFourthReviewOpensClosablePaywall() {
        launch()
        tap("today.start")
        for _ in 0..<3 { tap("focus.done", scrolling: "focus.scroll") }
        tap("today.fourth", scrolling: "today.scroll")
        XCTAssertTrue(element("paywall.panel").waitForExistence(timeout: 5))
        tap("paywall.close")
        XCTAssertTrue(element("today.title").waitForExistence(timeout: 5))
        XCTAssertFalse(element("paywall.panel").exists)
    }

    func testStoreScreenshots() throws {
        for language in Language.allCases {
            launch(language, extra: ["-skip-first-paywall", "-store-shots"])
            let tag = "store-\(language.rawValue)-"
            XCTAssertTrue(element("today.title").waitForExistence(timeout: 8))
            try shot(tag + "01-today")
            tap("today.start")
            XCTAssertTrue(element("focus.card").waitForExistence(timeout: 5))
            try shot(tag + "02-card")
            tap("focus.back")
            tap("tab.inbox")
            XCTAssertTrue(element("inbox.title").waitForExistence(timeout: 5))
            try shot(tag + "03-inbox")
            tap("tab.settings")
            tap("settings.share", scrolling: "settings.scroll")
            XCTAssertTrue(element("share.card").waitForExistence(timeout: 5))
            try shot(tag + "04-share")
            tap("share.close")
            tap("settings.milestones", scrolling: "settings.scroll")
            tap("milestone.streak", scrolling: "page.scroll")
            XCTAssertTrue(element("share.card").waitForExistence(timeout: 5))
            try shot(tag + "05-milestone")
        }
    }
}
