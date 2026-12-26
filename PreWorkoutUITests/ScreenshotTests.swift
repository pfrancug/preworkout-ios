import XCTest

/// Walks the main screens with sample data and saves a picture of each, so
/// layout problems can be seen without a phone. Run by the Screenshots workflow.
@MainActor
final class ScreenshotTests: XCTestCase {
    private var app = XCUIApplication()
    private var number = 0

    func testMainScreens() {
        continueAfterFailure = true
        app.launchArguments = ["-uiDemo", "-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        app.launchEnvironment["SCREENSHOT_DIR"] = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] ?? ""
        app.launch()

        _ = app.tabBars.firstMatch.waitForExistence(timeout: 30)
        shot("today")

        tab("Workouts")
        shot("workouts")
        if tap("Upper body") {
            shot("workout-detail")
            app.navigationBars.buttons.firstMatch.tap()
        }
        tab("Calendar")
        shot("calendar")
        tab("Body")
        shot("body")
        tab("Profile")
        shot("profile")
        if tap("Settings"), tap("Preferences") {
            shot("preferences")
        }

        tab("Today")
        guard tap("Repeat a workout") else { return }
        shot("start-sheet")
        guard tap("Upper body") else { return }
        shot("live-set")
        guard tap("Workout menu") else { return }
        shot("live-menu")
        guard tap("Finish workout") else { return }
        shot("finish-alert")
        guard tap("Skip unfinished") else { return }
        shot("finish")
        let title = app.textFields["Add a title"]
        if !title.exists { app.swipeUp() }
        if title.waitForExistence(timeout: 5) {
            title.tap()
            shot("finish-keyboard")
        }
    }

    private func tab(_ name: String) {
        let button = app.tabBars.buttons[name]
        if button.waitForExistence(timeout: 10) { button.tap() } else { XCTFail("No tab \(name)") }
    }

    /// Taps the first button, or failing that any element, whose label starts with `label`.
    private func tap(_ label: String) -> Bool {
        let matches = NSPredicate(format: "label BEGINSWITH %@", label)
        let button = app.buttons.matching(matches).firstMatch
        if button.waitForExistence(timeout: 8) {
            button.tap()
            return true
        }
        let any = app.staticTexts.matching(matches).firstMatch
        if any.exists {
            any.tap()
            return true
        }
        XCTFail("Nothing labelled \(label)")
        shot("missing-\(label)")
        return false
    }

    private func shot(_ name: String) {
        Thread.sleep(forTimeInterval: 2)
        number += 1
        guard let folder = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] else { return }
        let file = String(format: "%02d-%@.png", number, name.replacingOccurrences(of: " ", with: "-"))
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: URL(fileURLWithPath: folder).appendingPathComponent(file))
    }
}
