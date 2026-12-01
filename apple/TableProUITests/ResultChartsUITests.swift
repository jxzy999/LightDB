import XCTest

final class ResultChartsUITests: UITestCase {
    func testSQLiteResultsOpenAsAChart() throws {
        let (launch, _) = try launchWithFixtureTable("track")
        showResultView("Chart", in: launch.app)

        let chart = launch.window.descendants(matching: .any)["result-chart"].firstMatch
        XCTAssertTrue(chart.waitToExist(timeout: 15), "The loaded SQLite rows must render in the chart")
    }
}
