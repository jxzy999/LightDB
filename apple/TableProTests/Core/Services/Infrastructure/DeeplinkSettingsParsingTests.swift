//
//  DeeplinkSettingsParsingTests.swift
//  TableProTests
//

import Foundation
@testable import TablePro
import Testing

@MainActor
struct DeeplinkSettingsParsingTests {
    private func pane(for link: String) throws -> SettingsPane? {
        let url = try #require(URL(string: link))
        let outcome = URLClassifier.classify(url)
        guard case .some(.success(.openSettings(let pane))) = outcome else {
            Issue.record("Expected .openSettings for \(link), got \(String(describing: outcome))")
            return nil
        }
        return pane
    }

    @Test("A bare link asks for no pane", arguments: ["lightdb://settings", "lightdb://settings/"])
    func bareLinkAsksForNoPane(link: String) throws {
        #expect(try pane(for: link) == nil)
    }

    @Test("A known id opens its pane")
    func knownIdOpensItsPane() throws {
        #expect(try pane(for: "lightdb://settings/mcp") == .mcp)
        #expect(try pane(for: "lightdb://settings/plugins") == .plugins)
    }

    @Test(
        "An unknown id asks for no pane instead of failing",
        arguments: ["lightdb://settings/nope", "lightdb://settings/MCP", "lightdb://settings/account", "lightdb://settings/license"]
    )
    func unknownIdAsksForNoPane(link: String) throws {
        #expect(try pane(for: link) == nil)
    }

    @Test("Path segments after the pane are ignored")
    func extraSegmentsAreIgnored() throws {
        #expect(try pane(for: "lightdb://settings/mcp/authentication") == .mcp)
        #expect(try pane(for: "lightdb://settings/ai/providers/openai/") == .ai)
    }

    @Test("Query items are ignored")
    func queryIsIgnored() throws {
        #expect(try pane(for: "lightdb://settings/sync?section=status") == .sync)
        #expect(try pane(for: "lightdb://settings?pane=mcp") == nil)
    }

    @Test("A percent-encoded id is decoded before matching")
    func percentEncodedIdIsDecoded() throws {
        #expect(try pane(for: "lightdb://settings/%6Dcp") == .mcp)
    }
}
