import XCTest

final class PrimaryKeyEditingUITests: UITestCase {
    func testReplaceAndReorderSQLitePrimaryKeyFromStructure() throws {
        let (launch, _) = try launchWithFixtureTable("document")
        let app = launch.app
        let window = launch.window
        let sheet = window.children(matching: .sheet).firstMatch
        let keySQL = "SELECT name FROM pragma_table_info('document') WHERE pk > 0 ORDER BY pk"
        let dataSQL = "SELECT rowid, id, label, payload FROM document ORDER BY id"
        let originalRows = try XCTUnwrap(FixtureFile.rows(dataSQL, in: launch.database))
        XCTAssertEqual(originalRows.count, 2)
        XCTAssertEqual(FixtureFile.rows(keySQL, in: launch.database), [["id"]])

        showStructure(in: app, window: window)
        clickEnabled(window.buttons["structure-primary-key-edit"].firstMatch)
        let oldMember = member("id", in: sheet)
        XCTAssertTrue(waitUntilHittable(oldMember, timeout: 10))
        oldMember.click()
        clickEnabled(sheet.buttons["primary-key-remove"].firstMatch)
        XCTAssertTrue(waitForPredicate(timeout: 10) { !oldMember.exists })

        add("label", in: sheet, app: app)
        add("payload", in: sheet, app: app)
        clickEnabled(sheet.buttons["primary-key-up"].firstMatch)
        clickEnabled(sheet.buttons["primary-key-apply"].firstMatch)
        XCTAssertTrue(waitForPredicate(timeout: 10) { !sheet.exists })

        app.typeShortcut(.previewSQL)
        let expectedDDL = #"PRIMARY KEY ("payload", "label")"#
        let preview = editorTextView(in: sheet)
        XCTAssertTrue(waitForPredicate(timeout: 20) { preview.exists && (preview.value as? String)?.contains(expectedDDL) == true })
        XCTAssertEqual(FixtureFile.rows(keySQL, in: launch.database), [["id"]], "Preview must leave the original key on disk")
        clickEnabled(sheet.buttons["Done"].firstMatch)
        XCTAssertTrue(waitForPredicate(timeout: 10) { !sheet.exists })

        app.typeShortcut(.save)
        let rebuild = sheet.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label == %@", "sql-review-execute", "Apply and Rebuild"
        )).firstMatch
        XCTAssertTrue(waitForPredicate(timeout: 20) { preview.exists && (preview.value as? String)?.contains(expectedDDL) == true })
        clickEnabled(rebuild)
        XCTAssertTrue(
            waitForPredicate(timeout: 20) { FixtureFile.rows(keySQL, in: launch.database) == [["payload"], ["label"]] },
            "The saved database must report the chosen membership and order"
        )
        XCTAssertEqual(FixtureFile.rows(dataSQL, in: launch.database), originalRows)
    }

    private func add(_ column: String, in sheet: XCUIElement, app: XCUIApplication) {
        clickEnabled(sheet.descendants(matching: .any).matching(identifier: "primary-key-add").firstMatch)
        let item = contextMenuItem(column, in: app)
        XCTAssertTrue(waitUntilHittable(item, timeout: 10))
        item.click()
        XCTAssertTrue(member(column, in: sheet).waitToExist(timeout: 10))
    }

    private func member(_ column: String, in sheet: XCUIElement) -> XCUIElement {
        sheet.descendants(matching: .any).matching(identifier: "primary-key-member-\(column)").firstMatch
    }

    private func clickEnabled(_ control: XCUIElement) {
        XCTAssertTrue(waitForPredicate(timeout: 15) { control.exists && control.isEnabled && control.isHittable })
        control.click()
    }
}
