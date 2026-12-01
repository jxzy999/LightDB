import XCTest

final class SettingsDeeplinkUITests: UITestCase {
    func testASettingsLinkOpensItsPane() throws {
        let app = try launchOpeningURL("lightdb://settings/appearance")

        let settings = window("settings", in: app)
        XCTAssertTrue(settings.waitToExist(timeout: 10), "A settings link must open the settings window")
        XCTAssertTrue(
            waitForPredicate(timeout: 5) { settings.title == "Appearance" },
            "The link must open the Appearance pane, the window is titled \(settings.title)"
        )
    }
}
