import XCTest

/// Walks the main screens on an iPad simulator, runs Xcode's accessibility audit on each and keeps a picture.
/// Every finding is printed as one "AUDIT" line and the run goes on. Needs a book to import:
/// TEST_RUNNER_KLOPFGEIST_UI_BOOK=/path/to/book.drafttalk; pictures go to TEST_RUNNER_KLOPFGEIST_SHOTS=/folder.
final class ScreenAuditUITests: XCTestCase {
    private var book: String!

    override func setUpWithError() throws {
        guard let path = ProcessInfo.processInfo.environment["KLOPFGEIST_UI_BOOK"] else { throw XCTSkip("set TEST_RUNNER_KLOPFGEIST_UI_BOOK") }
        book = path
        continueAfterFailure = true
    }

    private func launch(_ env: [String: String] = [:], args: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DRAFTTALK_IMPORT"] = book
        env.forEach { app.launchEnvironment[$0.key] = $0.value }
        app.launchArguments += args
        app.launch()
        allowMicrophone()
        return app
    }

    /// The system's microphone question belongs to SpringBoard, not the app.
    private func allowMicrophone() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for _ in 0..<2 {
            let allow = springboard.buttons["Allow"]
            if allow.waitForExistence(timeout: 4) { allow.tap() } else { return }
        }
    }

    private func audit(_ screen: String, _ app: XCUIApplication) throws {
        sleep(2)
        var count = 0
        try app.performAccessibilityAudit { issue in
            count += 1
            print("AUDIT | \(screen) | \(issue.auditType.rawValue) | \((issue.element?.label ?? "-").prefix(60)) | \(issue.compactDescription)")
            return true
        }
        print("AUDIT-COUNT | \(screen) | \(count)")
        if let dir = ProcessInfo.processInfo.environment["KLOPFGEIST_SHOTS"] {
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(screen).png"))
        }
    }

    func testLibraryAndPlayer() throws {
        let app = launch(["DRAFTTALK_OPEN": "0"])
        XCTAssertTrue(app.buttons["Play"].firstMatch.waitForExistence(timeout: 20) || app.staticTexts["Abstract"].waitForExistence(timeout: 5))
        try audit("player", app)
    }

    func testNotesAndACommentsDetail() throws {
        let app = launch(["DRAFTTALK_OPEN": "0", "DRAFTTALK_SHOW": "notes"])
        let comment = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Which reviewers'")).firstMatch
        XCTAssertTrue(comment.waitForExistence(timeout: 20))
        try audit("notes", app)
        comment.tap()
        try audit("comment-detail", app)
    }

    func testSheets() throws {
        for sheet in ["chapters", "export"] {
            let app = launch(["DRAFTTALK_OPEN": "0", "DRAFTTALK_SHOW": sheet])
            try audit("sheet-\(sheet)", app)
            app.terminate()
        }
        let app = launch(["DRAFTTALK_SHOW": "settings"])
        try audit("settings", app)
        app.terminate()
        let samples = launch(["DRAFTTALK_SHOW": "samples"])
        try audit("samples", samples)
    }

    /// The largest accessibility text size and a light theme.
    func testLargeTextAndLightTheme() throws {
        let large = launch(["DRAFTTALK_OPEN": "0"], args: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        try audit("player-largest-text", large)
        large.terminate()
        let light = launch(["DRAFTTALK_OPEN": "0", "DRAFTTALK_SHOW": "notes"], args: ["-colorTheme", "gruvboxLight"])
        try audit("notes-gruvbox-light", light)
    }
}
